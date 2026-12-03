//
//  Molecule3DView.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 9/22/26.
//

import SwiftUI
import RealityKit

//remembers where everything started when a drag begins
private class DragState {
    var startPositions: [Int: SIMD3<Float>] = [:] //atom id -> position when the drag started
    var panelStartOffset: SIMD3<Float>? //where a panel was when you grabbed its grab bar
    var spinStart: simd_quatf? //how the molecule was turned when you started spinning it (iPad/Mac)
    var zoomStart: Float?      //how zoomed in it was when you started pinching (iPad/Mac)
}

//the flat plane the diagram gets drawn on. picked once when the morph starts so it faces you,
//and forgotten when the molecule goes back to 3D
private struct DiagramPlane {
    let right: SIMD3<Float>
    let up: SIMD3<Float>
    let normal: SIMD3<Float> //points from the diagram toward you

    var rotation: simd_quatf { simd_quatf(simd_float3x3(columns: (right, up, normal))) }
}

private class SceneState {
    weak var hud: Entity? //the head-following entity the panels hang off (vision pro)
    var diagramPlane: DiagramPlane?
    var paneMesh: MeshResource?
    var paneSize: SIMD2<Float>?
    var metalElement: String? //which metal's lattice is in the room right now (vision pro)
}

//meshes + materials are made once and reused, because the scene gets rebuilt every frame while it morphs
private enum SceneAssets {
    static let atomRadius: Float = 0.04
    static let atomMesh = MeshResource.generateSphere(radius: atomRadius)
    static let bondMesh = MeshResource.generateCylinder(height: 1, radius: 0.006) //stretched to the right length later
    static let dotRadius: Float = 0.006
    static let dotMesh = MeshResource.generateSphere(radius: dotRadius) //one electron
    //the black border: a slightly bigger black ball around each dot, drawn inside-out
    //(only its back half renders, so you see the colored dot with a black ring around it)
    static let dotOutlineMesh = MeshResource.generateSphere(radius: dotRadius * 1.4)
    static let dotOutlineMaterial: UnlitMaterial = {
        var material = UnlitMaterial(color: .black)
        material.faceCulling = .front
        return material
    }()
    static let bondMaterial = SimpleMaterial(color: .gray, isMetallic: false)
    static let labelMaterial = UnlitMaterial(color: .black) //black letters on the light pane
    //charge badges ("+", "2-") floating next to ions: the usual chemistry colors, red-ish for +, blue for -
    static let positiveMaterial = UnlitMaterial(color: SimpleMaterial.Color(red: 1.0, green: 0.35, blue: 0.2, alpha: 1))
    static let negativeMaterial = UnlitMaterial(color: SimpleMaterial.Color(red: 0.25, green: 0.55, blue: 1.0, alpha: 1))
    static let ionicDashes = 6 //an ionic bond is drawn as this many short pieces (a dashed line)
    //the "paper" the flat diagram sits on
    static let paneMaterial = SimpleMaterial(color: SimpleMaterial.Color(white: 0.96, alpha: 1), roughness: 0.9, isMetallic: false)

    private static var atomMaterials: [String: SimpleMaterial] = [:]
    private static var highlightMaterials: [AxialKind: SimpleMaterial] = [:]

    //axial/equatorial highlight colors (same as the 2D diagram's)
    static func highlightedBondMaterial(_ highlight: AxialKind?) -> SimpleMaterial {
        guard let highlight else { return bondMaterial }
        if let cached = highlightMaterials[highlight] { return cached }
        let c = highlight.rgb
        let material = SimpleMaterial(color: SimpleMaterial.Color(red: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue), alpha: 1),
                                      isMetallic: false)
        highlightMaterials[highlight] = material
        return material
    }
    private static var electronMaterials: [String: UnlitMaterial] = [:]
    private static var labelMeshes: [String: MeshResource] = [:]

    static func atomMaterial(for element: String, selected: Bool) -> SimpleMaterial {
        let key = selected ? "selected" : element
        if let cached = atomMaterials[key] { return cached }
        let color: SimpleMaterial.Color
        if selected {
            color = .yellow
        } else {
            let c = Elements.rgb(for: element) //same colors as the 2D view and sidebar
            color = SimpleMaterial.Color(red: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue), alpha: 1)
        }
        let material = SimpleMaterial(color: color, isMetallic: false)
        atomMaterials[key] = material
        return material
    }

    //an electron dot is the same color as its atom (unlit = same brightness from every side)
    static func electronMaterial(for element: String) -> UnlitMaterial {
        if let cached = electronMaterials[element] { return cached }
        let c = Elements.rgb(for: element)
        let material = UnlitMaterial(color: SimpleMaterial.Color(red: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue), alpha: 1))
        electronMaterials[element] = material
        return material
    }

    //3D text for "O", "OH", "NH₂"... (text meshes are slow to make, so each one is made once)
    static func labelMesh(for text: String) -> MeshResource {
        if let cached = labelMeshes[text] { return cached }
        let mesh = MeshResource.generateText(text, extrusionDepth: 0.002, font: .systemFont(ofSize: 0.035))
        labelMeshes[text] = mesh
        return mesh
    }
}

struct Molecule3DView: View {
    @ObservedObject var viewModel: MoleculeBuilderVM
    //true = floating in the room (vision pro immersive space)
    //false = inside a flat window (iPad / Mac) with drag-and-drop from the sidebar
    var isImmersive: Bool = false
    @State private var dragState = DragState() //@State so it survives the view being recreated mid-drag

    #if os(visionOS)
    @Environment(\.physicalMetrics) private var physicalMetrics //converts screen points to real meters
    @State private var headFollower = HeadFollower() //moves the floating panels along with your head
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    #endif

    @State private var isDropTargeted = false //true while you're dragging an element over the space
    @State private var sceneState = SceneState()

    //iPad/Mac only: drag empty space to spin the molecule, pinch to zoom (vision pro has your real head for that)
    @State private var viewSpin = simd_quatf(angle: 0, axis: [0, 1, 0]) //no turn
    @State private var viewZoom: Float = 1
    private let zoomRange: ClosedRange<Float> = 0.3...5
    private var viewIsChanged: Bool { viewZoom != 1 || abs(viewSpin.angle) > 0.001 }

    var body: some View {
        if isImmersive {
            // nothing behind it, no drop zone: atoms just float in the room
            moleculeScene
                #if os(visionOS)
                .task { await headFollower.start() }
                //while you're building, the floating sidebar is the only UI, so close the big window
                .onAppear { dismissWindow(id: MoleculeBuilderVM.mainWindowID) }
                //space closed (Done button, or the system closed it): bring the home window back
                .onDisappear {
                    headFollower.stop()
                    openWindow(id: MoleculeBuilderVM.mainWindowID)
                }
                #endif
        } else {
            windowedScene
        }
    }

    //the 3D molecule itself used by both versions
    private var moleculeScene: some View {
        RealityView { content in
            //everything goes inside one "root" entity so drags have a parent to measure against
            let root = Entity()
            root.name = "root"
            if isImmersive {
                //in the room, (0,0,0) is the floor under you
                root.position = SIMD3(0, 1.3, -0.8)
            }
            content.add(root)

            if !isImmersive {
                //an invisible wall behind the molecule: dragging on empty space hits this,
                //which is how a drag knows to spin the view instead of moving an atom
                let background = Entity()
                background.name = "background"
                background.components.set(CollisionComponent(shapes: [.generateBox(width: 20, height: 20, depth: 0.01)]))
                background.components.set(InputTargetComponent())
                background.position = SIMD3(0, 0, -1) //behind everything, so atoms and bonds get picked first
                content.add(background)
            }

            #if os(visionOS)
            //metallic bonding: a metal's lattice floats here, to the right of your molecule, when you pick one
            if isImmersive {
                let metal = Entity()
                metal.name = "metal-holder"
                metal.position = SIMD3(0.55, 1.25, -0.95)
                content.add(metal)
            }

            //the floating panels (sidebar + notes) that follow your head around
            if isImmersive {
                let hud = makeHUD()
                sceneState.hud = hud
                content.add(hud)
                headFollower.follow(hud, in: content)
            }
            #endif
        } update: { content in
            #if os(visionOS)
            //notes + diagram panels only show when you open them from the sidebar
            let hud = content.entities.first(where: { $0.name == "hud" })
            hud?.findEntity(named: "panel-notes")?.isEnabled = viewModel.showNotesPanel
            hud?.findEntity(named: "panel-diagram")?.isEnabled = viewModel.showDiagramPanel
            hud?.findEntity(named: "panel-metal")?.isEnabled = viewModel.metallicElement != nil

            //metallic bonding: swap the lattice in the room when a different metal is picked (or remove it)
            if let metal = content.entities.first(where: { $0.name == "metal-holder" }),
               sceneState.metalElement != viewModel.metallicElement {
                sceneState.metalElement = viewModel.metallicElement
                metal.children.removeAll()
                if let symbol = viewModel.metallicElement {
                    let spacing: Float = 0.09
                    let lattice = MetalLattice.make(symbol, spacing: spacing)
                    metal.addChild(lattice)
                    MetalLattice.startElectronSea(in: lattice, spacing: spacing)
                }
            }
            for (name, home) in Self.panelHomes {
                guard let panel = hud?.findEntity(named: name) else { continue }
                //its home spot + however far you've dragged it
                panel.position = home + (viewModel.panelOffsets[name] ?? .zero)
            }
            #endif

            guard let root = content.entities.first(where: { $0.name == "root" }) else { return }
            if !isImmersive {
                //the whole molecule turns and zooms together (around the middle of the view)
                root.orientation = viewSpin
                root.scale = SIMD3(repeating: viewZoom)
            }
            //rebuild the scene from the view model every time it changes
            //(during the diagram morph that's every frame, which is why the meshes are cached)
            rebuildMolecule(in: root)
        }
        .simultaneousGesture(tapGesture)
        .simultaneousGesture(dragGesture)
        //pinch-to-zoom is for the flat window only. in the room it's switched off completely, because a
        //gesture on the whole space also grabs pinches meant for the floating panels (like scrolling the sidebar)
        .simultaneousGesture(zoomGesture, including: isImmersive ? .none : .all)
    }

    //the flat-window version (iPad / Mac): same molecule, plus a drop zone for the sidebar
    private var windowedScene: some View {
        GeometryReader { geometry in
            moleculeScene
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(Rectangle())
                //drop an element from the left sidebar right where you let go
                .dropDestination(for: String.self) { droppedItems, location in
                    guard let element = droppedItems.first else { return false }
                    //the 3D origin is the middle of this view and y goes up in 3D but down on screen
                    let x = pointsToMeters(location.x - geometry.size.width / 2)
                    let y = -pointsToMeters(location.y - geometry.size.height / 2)
                    //undo the spin + zoom so the atom lands under your finger even when the view is turned
                    let spot = viewToMolecule(SIMD3(x, y, 0))
                    viewModel.addAtom(element: element, at: (spot.x, spot.y, spot.z))
                    return true
                } isTargeted: { targeted in
                    isDropTargeted = targeted
                }
                //green outline while you're holding an element over the space
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(isDropTargeted ? Color.green : Color.gray.opacity(0.3), lineWidth: isDropTargeted ? 4 : 1)
                        .allowsHitTesting(false)
                )
                //how to move around + a way back to the starting view
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 10) {
                        Text("Drag empty space to spin · pinch to zoom")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        //zoom buttons: for a mouse with no trackpad, the simulator, or anyone who finds pinching awkward
                        ControlGroup {
                            Button {
                                zoom(by: 1 / 1.25)
                            } label: {
                                Label("Zoom out", systemImage: "minus.magnifyingglass")
                            }
                            .disabled(viewZoom <= zoomRange.lowerBound)
                            Button {
                                zoom(by: 1.25)
                            } label: {
                                Label("Zoom in", systemImage: "plus.magnifyingglass")
                            }
                            .disabled(viewZoom >= zoomRange.upperBound)
                        }
                        .labelStyle(.iconOnly)
                        .fixedSize()
                        if viewIsChanged {
                            Button {
                                withAnimation {
                                    viewSpin = simd_quatf(angle: 0, axis: [0, 1, 0])
                                    viewZoom = 1
                                }
                            } label: {
                                Label("Reset view", systemImage: "arrow.counterclockwise")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                }
        }
    }

    //a spot/direction in the window's space -> the same spot in the molecule's own (unturned, unzoomed) space
    private func viewToMolecule(_ point: SIMD3<Float>) -> SIMD3<Float> {
        viewSpin.inverse.act(point) / viewZoom
    }

    // MARK: - spin + zoom (iPad / Mac)

    //drag on empty space: left/right turns the molecule around, up/down tips it toward/away from you
    private func spin(by translation: CGSize) {
        if dragState.spinStart == nil { dragState.spinStart = viewSpin }
        let radiansPerPoint: Float = 0.4 * .pi / 180 //0.4 degrees per point you drag
        let turn = simd_quatf(angle: Float(translation.width) * radiansPerPoint, axis: [0, 1, 0])
        let tip = simd_quatf(angle: Float(translation.height) * radiansPerPoint, axis: [1, 0, 0])
        //applied on top of where it started, in screen directions, so it always turns the way your finger goes
        viewSpin = (turn * tip * (dragState.spinStart ?? viewSpin)).normalized
    }

    //the + / - buttons: zoom a step in or out, smoothly, without going past the limits
    private func zoom(by factor: Float) {
        withAnimation {
            viewZoom = min(max(viewZoom * factor, zoomRange.lowerBound), zoomRange.upperBound)
        }
    }

    //pinch (or trackpad pinch on Mac) to zoom
    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !isImmersive else { return }
                if dragState.zoomStart == nil { dragState.zoomStart = viewZoom }
                let zoomed = (dragState.zoomStart ?? viewZoom) * Float(value.magnification)
                viewZoom = min(max(zoomed, zoomRange.lowerBound), zoomRange.upperBound)
            }
            .onEnded { _ in
                dragState.zoomStart = nil
            }
    }

    // MARK: - building the scene

    //draws the molecule somewhere between normal 3D (progress 0) and the flat diagram (progress 1)
    private func rebuildMolecule(in root: Entity) {
        root.children.removeAll()

        let progress = Float(viewModel.diagramProgress)
        let kind = viewModel.diagramKind
        let interactive = progress == 0 //no tapping/dragging while it's a diagram

        //pick the diagram's flat plane once, when the morph starts, so it faces wherever you're standing
        if progress == 0 {
            sceneState.diagramPlane = nil
        } else if sceneState.diagramPlane == nil {
            sceneState.diagramPlane = makeDiagramPlane(in: root)
        }
        let plane = sceneState.diagramPlane

        //where every atom is drawn right now: slide from its 3D spot toward its diagram spot
        let targets = (progress > 0 && plane != nil) ? diagramTargets(plane: plane!) : [:]
        var shown: [Int: SIMD3<Float>] = [:]
        for atom in viewModel.atoms {
            let start = SIMD3(atom.xcoord, atom.ycoord, atom.zcoord)
            if let end = targets[atom.idAtom] {
                shown[atom.idAtom] = start + (end - start) * progress
            } else {
                shown[atom.idAtom] = start
            }
        }

        let skeletalIDs = bondLineIDs

        // atoms
        for atom in viewModel.atoms {
            guard let position = shown[atom.idAtom] else { continue }
            let scale = atomScale(atom, kind: kind, progress: progress, skeletalIDs: skeletalIDs)
            if scale > 0.001 {
                root.addChild(makeAtomEntity(for: atom, at: position, scale: scale, interactive: interactive))
            }
        }

        // bonds
        var thickness: [Int: Float] = [:]
        for bond in viewModel.bonds {
            let highlight = viewModel.highlight(for: bond) //axial/equatorial checkboxes (chair cyclohexane)
            thickness[bond.idBond] = bondThickness(bond, kind: kind, progress: progress, skeletalIDs: skeletalIDs)
                * (highlight == nil ? 1 : 1.4) //a bit thicker so the colored ones stand out
            for line in 0..<lineCount(for: bond.bondType) {
                let cylinder = ModelEntity(mesh: SceneAssets.bondMesh, materials: [SceneAssets.highlightedBondMaterial(highlight)])
                cylinder.name = "bond-\(bond.idBond)-\(line)"
                if interactive {
                    //a fatter invisible box around the bond so it's easy to tap (for delete mode)
                    //the box is 1m tall like the mesh, so it stretches with the bond too
                    cylinder.components.set(CollisionComponent(shapes: [.generateBox(size: [0.03, 1, 0.03])]))
                    cylinder.components.set(InputTargetComponent())
                    #if os(visionOS)
                    cylinder.components.set(HoverEffectComponent())
                    #endif
                }
                root.addChild(cylinder)
            }
        }
        //as labels fade in, bonds stop a little short of them so the lines don't run through the letters
        var trim: [Int: Float] = [:]
        if progress > 0.5 {
            let labelGap = 0.024 * min(1, (progress - 0.5) * 2)
            for atom in viewModel.atoms where hasLabel(atom, kind: kind, skeletalIDs: skeletalIDs) {
                trim[atom.idAtom] = labelGap
            }
        }
        //on the diagram pane, double/triple lines spread out flat along the pane (side by side as you look at it)
        //instead of possibly lining up one behind the other
        //ionic bonds in a Lewis diagram: the dashed line stops before the label AND its lone-pair dots,
        //so it doesn't run through Cl-'s electrons
        var bondTrim: [Int: (Float, Float)] = [:]
        if kind == .lewis, progress > 0.5, let plane {
            let fade = min(1, (progress - 0.5) * 2)
            for bond in viewModel.bonds where bond.bondType == .ionic {
                guard let a = shown[bond.idAtom1], let b = shown[bond.idAtom2],
                      let atomA = viewModel.atoms.first(where: { $0.idAtom == bond.idAtom1 }),
                      let atomB = viewModel.atoms.first(where: { $0.idAtom == bond.idAtom2 }) else { continue }
                let dx = simd_dot(b - a, plane.right), dy = simd_dot(b - a, plane.up)
                let length = (dx * dx + dy * dy).squareRoot()
                guard length > 0.0001 else { continue }
                bondTrim[bond.idBond] = (lewisClearance(atomA, dx / length, dy / length) * fade,
                                         lewisClearance(atomB, -dx / length, -dy / length) * fade)
            }
        }
        //on the diagram pane, double/triple lines spread out flat along the pane (side by side as you look at it)
        //instead of possibly lining up one behind the other
        layoutBonds(in: root, positions: shown, thickness: thickness, trim: trim, bondTrim: bondTrim,
                    facing: plane?.normal ?? SIMD3(0, 0, 1))

        // the pane the diagram flattens onto (fades in as the molecule flattens)
        if progress > 0, let plane {
            addPane(to: root, targets: targets, progress: progress, plane: plane)
        }

        // electrons + labels
        addElectrons(to: root, shown: shown, progress: progress, kind: kind, plane: plane, skeletalIDs: skeletalIDs)
        if progress < 0.5 {
            addChargeBadges(to: root, shown: shown, progress: progress)
        }
        if progress > 0.5, let plane {
            addLabels(to: root, shown: shown, progress: progress, kind: kind, plane: plane)
        }
    }

    private func makeAtomEntity(for atom: Atom, at position: SIMD3<Float>, scale: Float, interactive: Bool) -> ModelEntity {
        let isSelected = viewModel.selectedAtomIDsForBonding.contains(atom.idAtom)
        let sphere = ModelEntity(
            mesh: SceneAssets.atomMesh,
            materials: [SceneAssets.atomMaterial(for: atom.name, selected: isSelected)]
        )
        sphere.position = position
        sphere.scale = SIMD3(repeating: scale)
        if interactive {
            sphere.generateCollisionShapes(recursive: false)
            sphere.components.set(InputTargetComponent())
            #if os(visionOS)
            sphere.components.set(HoverEffectComponent()) // glows when you look at it
            #endif
        }
        sphere.name = "atom-\(atom.idAtom)"
        return sphere
    }

    // MARK: - diagram morph

    //which way is "toward you"? on vision pro that's where your head is; in a window it's the screen
    private func makeDiagramPlane(in root: Entity) -> DiagramPlane {
        let center = moleculeCenter()
        var toViewer = SIMD3<Float>(0, 0, 1)
        #if os(visionOS)
        if isImmersive, let head = headFollower.lastHeadPosition {
            toViewer = root.convert(position: head, from: nil) - center
        }
        #endif
        toViewer.y = 0 //keep the diagram standing up straight, even if you're looking down at it
        let normal = simd_length(toViewer) > 0.001 ? simd_normalize(toViewer) : SIMD3<Float>(0, 0, 1)
        let up = SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(up, normal))
        return DiagramPlane(right: right, up: up, normal: normal)
    }

    private func moleculeCenter() -> SIMD3<Float> {
        guard !viewModel.atoms.isEmpty else { return .zero }
        let sum = viewModel.atoms.reduce(SIMD3<Float>(0, 0, 0)) { $0 + SIMD3($1.xcoord, $1.ycoord, $1.zcoord) }
        return sum / Float(viewModel.atoms.count)
    }

    //where each atom ends up in the flat diagram (same spot in the room as the 3D molecule's center)
    private func diagramTargets(plane: DiagramPlane) -> [Int: SIMD3<Float>] {
        guard let layouts = viewModel.currentDiagram else { return [:] } //this shape's chair/boat drawing, or the flat one
        let center = moleculeCenter()
        let scale = MoleculeBuilderVM.angstromToScene
        var points = viewModel.diagramKind == .lewis ? layouts.lewis : layouts.skeletal
        if viewModel.diagramKind == .bondLine {
            //ring H's kept for axial/equatorial: the Lewis drawing has their spots (chair drawings use the same view for both)
            let kept = viewModel.keptHydrogenIDs
            points += layouts.lewis.filter { kept.contains($0.atomId) }
        }

        var targets: [Int: SIMD3<Float>] = [:]
        for point in points {
            targets[point.atomId] = center + (plane.right * point.x + plane.up * point.y) * scale
        }
        //bond-line drawings leave out the H's, so they slide into the atom they're attached to and shrink away
        for atom in viewModel.atoms where targets[atom.idAtom] == nil {
            let neighbor = neighborIDs(of: atom.idAtom).first { targets[$0] != nil }
            targets[atom.idAtom] = neighbor.flatMap { targets[$0] } ?? center
        }
        return targets
    }

    //everything that's still in the bond-line drawing: the skeleton, plus the ring H's kept for axial/equatorial
    private var bondLineIDs: Set<Int> {
        Set(viewModel.currentDiagram?.skeletal.map(\.atomId) ?? []).union(viewModel.keptHydrogenIDs)
    }

    private func neighborIDs(of atomID: Int) -> [Int] {
        viewModel.bonds.compactMap { bond in
            if bond.idAtom1 == atomID { return bond.idAtom2 }
            if bond.idAtom2 == atomID { return bond.idAtom1 }
            return nil
        }
    }

    //how big each atom's ball is during the morph (1 = normal size, 0 = gone).
    //in both diagrams the balls shrink away: Lewis replaces them with element symbols,
    //bond-line turns carbons into plain corners, drops the H's, and labels everything else ("OH")
    private func atomScale(_ atom: Atom, kind: DiagramKind, progress: Float, skeletalIDs: Set<Int>) -> Float {
        //a carbon in a straight line (C=C=C, C≡C) has no corner in a bond-line drawing,
        //so it keeps a small dot instead of vanishing (like in textbooks)
        if kind == .bondLine, isStraightCarbon(atom.idAtom) {
            return 1 - 0.8 * progress
        }
        return 1 - progress
    }

    private func isStraightCarbon(_ atomID: Int) -> Bool {
        viewModel.currentDiagram?.skeletal.first(where: { $0.atomId == atomID })?.straight == true
    }

    //which atoms get a written label in the finished diagram
    private func hasLabel(_ atom: Atom, kind: DiagramKind, skeletalIDs: Set<Int>) -> Bool {
        switch kind {
        case .lewis: return true
        case .bondLine: return (atom.name != "C" || atom.charge != 0) && skeletalIDs.contains(atom.idAtom) //charged atoms always get written
        }
    }

    //bond thickness during the morph (bonds to disappearing H's thin out to nothing in bond-line)
    private func bondThickness(_ bond: Bond, kind: DiagramKind, progress: Float, skeletalIDs: Set<Int>) -> Float {
        guard progress > 0 else { return 1 }
        var thickness: Float = 1
        //chair/boat drawings: the bonds closest to you get bolder as it flattens, like the textbook drawings
        if let closeness = viewModel.currentDiagram?.closeness(of: bond, kind: kind) {
            //(1 at the start of the morph -> 0.8 for the farthest ring bond up to 1.8 for the closest at the end)
            thickness *= 1 + (-0.2 + 1.0 * closeness * closeness) * progress
        }
        if kind == .bondLine {
            let keeps = skeletalIDs.contains(bond.idAtom1) && skeletalIDs.contains(bond.idAtom2)
            if !keeps { thickness *= 1 - progress } //bonds to hidden H's thin out to nothing
        }
        return thickness
    }

    //a light board behind the diagram, sized to fit it with some margin, like the diagram is drawn on paper
    private func addPane(to root: Entity, targets: [Int: SIMD3<Float>], progress: Float, plane: DiagramPlane) {
        guard !targets.isEmpty else { return }
        let center = moleculeCenter()
        //how far the diagram reaches left/right and up/down, measured along the pane
        let xs = targets.values.map { simd_dot($0 - center, plane.right) }
        let ys = targets.values.map { simd_dot($0 - center, plane.up) }
        let margin: Float = 0.07 //room for labels + lone pairs around the edge
        let width = (xs.max()! - xs.min()!) + margin * 2
        let height = (ys.max()! - ys.min()!) + margin * 2

        //the board's mesh only changes when the diagram's size does
        let size = SIMD2(width, height)
        if sceneState.paneSize != size || sceneState.paneMesh == nil {
            sceneState.paneMesh = MeshResource.generateBox(width: width, height: height, depth: 0.006, cornerRadius: 0.012)
            sceneState.paneSize = size
        }
        guard let mesh = sceneState.paneMesh else { return }

        let pane = ModelEntity(mesh: mesh, materials: [SceneAssets.paneMaterial])
        let middle = center
            + plane.right * ((xs.max()! + xs.min()!) / 2)
            + plane.up * ((ys.max()! + ys.min()!) / 2)
        pane.position = middle - plane.normal * 0.016 //just behind the diagram so the dots and bonds sit on top
        pane.orientation = plane.rotation
        pane.components.set(OpacityComponent(opacity: min(1, progress * 1.5))) //fades in a bit ahead of the morph
        root.addChild(pane)
    }

    //element symbols that fade in over the second half of the morph
    private func addLabels(to root: Entity, shown: [Int: SIMD3<Float>], progress: Float, kind: DiagramKind, plane: DiagramPlane) {
        let grow = min(1, (progress - 0.5) * 2) //0 at the halfway point, 1 at the end
        let skeletal = Dictionary(uniqueKeysWithValues: (viewModel.currentDiagram?.skeletal ?? []).map { ($0.atomId, $0) })

        for atom in viewModel.atoms {
            guard let position = shown[atom.idAtom] else { continue }
            //carbons and hydrogens aren't written in bond-line drawings
            guard hasLabel(atom, kind: kind, skeletalIDs: bondLineIDs) else { continue }
            let text: String
            switch kind {
            case .lewis:
                text = Elements.label(for: atom) //with its charge: Na⁺, Cl⁻
            case .bondLine:
                text = atom.name + hydrogenSuffix(skeletal[atom.idAtom]?.hydrogens ?? 0) + Elements.chargeText(atom.charge)
            }
            let mesh = SceneAssets.labelMesh(for: text)
            let label = ModelEntity(mesh: mesh, materials: [SceneAssets.labelMaterial])
            //text meshes start at their bottom-left corner, so shift it to be centered on the atom
            label.position = -mesh.bounds.center
            let holder = Entity()
            holder.position = position + plane.normal * 0.005 //just in front so it isn't inside a bond
            holder.orientation = plane.rotation
            holder.scale = SIMD3(repeating: grow)
            holder.addChild(label)
            root.addChild(holder)
        }
    }

    //a "+" / "2-" floating at the top right of each charged atom, always turned to face you.
    //it shrinks away in the first half of the diagram morph (the diagram's labels show the charge after that)
    private func addChargeBadges(to root: Entity, shown: [Int: SIMD3<Float>], progress: Float) {
        let shrink = 1 - progress * 2
        for atom in viewModel.atoms where atom.charge != 0 {
            guard let position = shown[atom.idAtom] else { continue }
            let size = abs(atom.charge) == 1 ? "" : "\(abs(atom.charge))"
            let mesh = SceneAssets.labelMesh(for: size + (atom.charge > 0 ? "+" : "−"))
            let badge = ModelEntity(mesh: mesh, materials: [atom.charge > 0 ? SceneAssets.positiveMaterial : SceneAssets.negativeMaterial])
            //up and to the right of the ball, a little in front of it (the holder turns to face you, so this does too)
            let r = SceneAssets.atomRadius
            badge.position = SIMD3(r * 0.8, r * 0.8, r * 1.1) - mesh.bounds.center
            let holder = Entity()
            holder.position = position
            holder.scale = SIMD3(repeating: shrink)
            holder.components.set(BillboardComponent())
            holder.addChild(badge)
            root.addChild(holder)
        }
    }

    private func hydrogenSuffix(_ count: Int) -> String {
        switch count {
        case 0: return ""
        case 1: return "H"
        default:
            let subscripts = ["₀", "₁", "₂", "₃", "₄", "₅", "₆", "₇", "₈", "₉"]
            return "H" + String(count).compactMap { Int(String($0)) }.map { subscripts[$0] }.joined()
        }
    }

    // MARK: - electrons

    private func addElectrons(to root: Entity, shown: [Int: SIMD3<Float>], progress: Float, kind: DiagramKind, plane: DiagramPlane?, skeletalIDs: Set<Int>) {
        //Lewis structures always show their lone pairs (they fade in over the second half of the morph).
        //otherwise dots only show when "show electrons" is on, and they fade out for bond-line
        let flat: Bool
        let dotScale: Float
        if kind == .lewis && progress > 0.5 && plane != nil {
            flat = true
            dotScale = min(1, (progress - 0.5) * 2)
        } else if viewModel.showElectrons && (progress == 0 || kind == .lewis) {
            flat = false
            dotScale = 1
        } else if viewModel.showElectrons && kind == .bondLine {
            flat = false
            dotScale = 1 - progress
        } else {
            return
        }
        guard dotScale > 0.001 else { return }

        //pairs spread out sideways from where you're looking
        let toViewer = plane?.normal ?? viewerDirection(in: root)
        let candidates = flat && plane != nil
            ? ElectronLayout.circleDirections(right: plane!.right, up: plane!.up)
            : ElectronLayout.sphereDirections

        for atom in viewModel.atoms {
            guard let center = shown[atom.idAtom],
                  let electrons = ElectronLayout.count(for: atom, bonds: viewModel.bonds),
                  !electrons.isEmpty else { continue }
            if kind == .bondLine && progress > 0 && !skeletalIDs.contains(atom.idAtom) { continue }

            //only covalent bonds take up a side: an ionic bond shares no electrons, so Cl- keeps all 4 sides (:Cl:)
            let covalentNeighbors: [Int] = viewModel.bonds.compactMap { bond in
                guard bond.bondType != .ionic else { return nil }
                if bond.idAtom1 == atom.idAtom { return bond.idAtom2 }
                if bond.idAtom2 == atom.idAtom { return bond.idAtom1 }
                return nil
            }
            var bondDirections = covalentNeighbors.compactMap { shown[$0].map { $0 - center } }
            if flat, let plane {
                //in the flat diagram, only the in-plane part of each bond direction matters
                bondDirections = bondDirections.map { $0 - plane.normal * simd_dot($0, plane.normal) }
            }
            let ballRadius = SceneAssets.atomRadius * atomScale(atom, kind: kind, progress: progress, skeletalIDs: skeletalIDs)
            var dots = ElectronLayout.dotPositions(
                center: center,
                bondDirections: bondDirections,
                electrons: electrons,
                distance: max(ballRadius + 0.015, 0.032), //outside the ball (the flat Lewis diagram adjusts this below)
                pairSpacing: 0.019, //wide enough that the two outlined dots of a pair don't overlap
                candidates: candidates,
                //flat diagram: spread each pair across the panel itself (not toward your head, which tilts
                //the pair so its two dots line up in front of each other and look like one blob)
                sideways: flat ? plane!.normal : toViewer
            )
            if flat, let plane {
                //Lewis diagram: put each group of dots just outside the label's box (so "Cl⁻" gets its
                //left/right dots past the letters, and top/bottom ones close above and below)
                let half = lewisLabelHalfSize(atom)
                let groups = electrons.lonePairs + electrons.unpaired
                let directions = ElectronLayout.spreadDirections(
                    count: groups,
                    avoiding: bondDirections.map { simd_length($0) > 0.00001 ? simd_normalize($0) : SIMD3(0, 1, 0) },
                    candidates: candidates
                )
                dots = []
                for (i, direction) in directions.enumerated() {
                    let reach = boxReach(half, simd_dot(direction, plane.right), simd_dot(direction, plane.up)) + Self.lewisDotGap
                    let spot = center + direction * reach
                    if i < electrons.lonePairs {
                        var across = simd_cross(direction, plane.normal)
                        if simd_length(across) < 0.0001 { across = plane.right }
                        across = simd_normalize(across) * 0.0085 //half the gap between the two dots of a pair
                        dots.append(spot + across)
                        dots.append(spot - across)
                    } else {
                        dots.append(spot)
                    }
                }
            }
            for spot in dots {
                //flat Lewis structure: plain black dots like the letters (textbook style).
                //floating 3D molecule: the atom's color with a black ring, so you can tell whose electrons are whose
                let dot: ModelEntity
                if flat {
                    dot = ModelEntity(mesh: SceneAssets.dotMesh, materials: [SceneAssets.labelMaterial])
                } else {
                    dot = ModelEntity(mesh: SceneAssets.dotMesh, materials: [SceneAssets.electronMaterial(for: atom.name)])
                    dot.addChild(ModelEntity(mesh: SceneAssets.dotOutlineMesh, materials: [SceneAssets.dotOutlineMaterial]))
                }
                dot.position = spot
                dot.scale = SIMD3(repeating: dotScale * (flat ? 0.8 : 1)) //a bit smaller in the diagram, like a textbook
                root.addChild(dot)
            }
        }
    }

    // MARK: - Lewis diagram spacing

    //how far outside a label's box the dots sit
    private static let lewisDotGap: Float = 0.009

    //half the width / height of an atom's label in the Lewis diagram ("Cl⁻" is wider than "H")
    private func lewisLabelHalfSize(_ atom: Atom) -> SIMD2<Float> {
        let size = SceneAssets.labelMesh(for: Elements.label(for: atom)).bounds.extents
        return SIMD2(size.x / 2, size.y / 2)
    }

    //distance from a label's center to the edge of its box, going in direction (dx, dy) on the pane
    private func boxReach(_ half: SIMD2<Float>, _ dx: Float, _ dy: Float) -> Float {
        let toSide = abs(dx) > 0.0001 ? half.x / abs(dx) : .infinity
        let toTopOrBottom = abs(dy) > 0.0001 ? half.y / abs(dy) : .infinity
        return min(toSide, toTopOrBottom)
    }

    //where an ionic bond's dashed line should stop next to this atom: past its label, and past its
    //dots too if it has any (Cl- does, Na+ doesn't)
    private func lewisClearance(_ atom: Atom, _ dx: Float, _ dy: Float) -> Float {
        let hasDots = !(ElectronLayout.count(for: atom, bonds: viewModel.bonds)?.isEmpty ?? true)
        return boxReach(lewisLabelHalfSize(atom), dx, dy) + (hasDots ? Self.lewisDotGap + 0.014 : 0.008)
    }

    //direction from the molecule toward you (used so electron pairs look like ":" from where you stand)
    private func viewerDirection(in root: Entity) -> SIMD3<Float> {
        #if os(visionOS)
        if isImmersive, let head = headFollower.lastHeadPosition {
            let toViewer = root.convert(position: head, from: nil) - moleculeCenter()
            if simd_length(toViewer) > 0.001 { return simd_normalize(toViewer) }
        }
        #endif
        return SIMD3(0, 0, 1)
    }

    private func pointsToMeters(_ points: CGFloat) -> Float {
        #if os(visionOS)
        return Float(physicalMetrics.convert(points, to: .meters))
        #else
        return Float(points) * 0.001 //same scale the 2D drag uses
        #endif
    }

    // MARK: - gestures

    //tap an atom to pick it for bonding, or in delete mode tap an atom/bond to remove it
    private var tapGesture: some Gesture {
        TapGesture()
            //only the molecule's own pieces (atoms, bonds, the spin wall all have collision shapes).
            //"any entity" would also include the floating panels, so their scroll views couldn't scroll
            .targetedToEntity(where: .has(CollisionComponent.self))
            .onEnded { value in
                if let atomID = extractAtomID(from: value.entity.name) {
                    viewModel.tapAtom(atomID)
                } else if let bondID = extractBondID(from: value.entity.name) {
                    viewModel.tapBond(bondID)
                }
            }
    }

    //drag an atom to move it (or its whole molecule, depending on the toggle)
    private var dragGesture: some Gesture {
        DragGesture()
            //only the molecule's own pieces (atoms, bonds, the spin wall all have collision shapes).
            //"any entity" would also include the floating panels, so their scroll views couldn't scroll
            .targetedToEntity(where: .has(CollisionComponent.self))
            .onChanged { value in
                //dragging empty space (the invisible wall behind the molecule) spins the view
                if value.entity.name == "background" {
                    spin(by: value.translation)
                    return
                }
                guard !viewModel.isShowingDiagram, //no moving atoms while it's a diagram
                      let grabbedID = extractAtomID(from: value.entity.name),
                      let root = value.entity.parent else { return }

                // first moment of the drag: figure out which atoms are moving and where they started
                if dragState.startPositions.isEmpty {
                    let movingIDs: Set<Int> = viewModel.moveMode == .molecule
                        ? viewModel.connectedAtomIDs(startingAt: grabbedID)
                        : [grabbedID]
                    for id in movingIDs {
                        if let entity = root.findEntity(named: "atom-\(id)") {
                            dragState.startPositions[id] = entity.position
                        }
                    }
                }

                //how far the drag has moved in 3D meters
                let delta: SIMD3<Float>
                #if os(visionOS)
                //on vision pro the drag has a real 3D location so things follow your hand
                let now = value.convert(value.location3D, from: .local, to: root)
                let start = value.convert(value.startLocation3D, from: .local, to: root)
                delta = now - start
                #else
                //on iPhone/iPad/Mac the drag is 2D: move across the screen, then undo the spin + zoom
                //so the atom follows your finger even when the molecule is turned
                delta = viewToMolecule(SIMD3(Float(value.translation.width) * 0.001,
                                             -Float(value.translation.height) * 0.001,
                                             0))
                #endif

                for (id, startPosition) in dragState.startPositions {
                    root.findEntity(named: "atom-\(id)")?.position = startPosition + delta
                }
                layoutBonds(in: root) //bonds stretch along while you drag
            }
            .onEnded { value in
                if value.entity.name == "background" {
                    dragState.spinStart = nil
                    return
                }
                guard let root = value.entity.parent else {
                    dragState.startPositions = [:]
                    return
                }
                //save where everything ended up
                var finalPositions: [Int: SIMD3<Float>] = [:]
                for id in dragState.startPositions.keys {
                    if let entity = root.findEntity(named: "atom-\(id)") {
                        finalPositions[id] = entity.position
                    }
                }
                dragState.startPositions = [:]
                viewModel.updateAtomPositions(finalPositions)
            }
    }

    #if os(visionOS)
    //called by a panel's GrabBar while you drag it. it still follows your head, just from the new spot
    //roomDelta = how far your hand moved since you grabbed the bar, in room directions (meters)
    private func movePanel(named name: String, by roomDelta: SIMD3<Float>) {
        guard let hud = sceneState.hud else { return }
        if dragState.panelStartOffset == nil {
            dragState.panelStartOffset = viewModel.panelOffsets[name] ?? .zero
        }
        //turn the room direction into the hud's directions (so "left" means your left even if you've turned)
        let localDelta = hud.convert(direction: roomDelta, from: nil)
        viewModel.panelOffsets[name] = (dragState.panelStartOffset ?? .zero) + localDelta
    }
    #endif

    private func extractAtomID(from entityName: String) -> Int? {
        let parts = entityName.split(separator: "-")
        guard parts.count == 2, parts[0] == "atom", let id = Int(parts[1]) else { return nil }
        return id
    }

    //bond entities are named "bond-<bond id>-<which line>"
    private func extractBondID(from entityName: String) -> Int? {
        let parts = entityName.split(separator: "-")
        guard parts.count == 3, parts[0] == "bond", let id = Int(parts[1]) else { return nil }
        return id
    }

    // MARK: - floating panels (vision pro)

    #if os(visionOS)
    //where each draggable panel sits before you drag it anywhere (meters from your eyes)
    private static let panelHomes: [String: SIMD3<Float>] = [
        "panel-sidebar": SIMD3(-0.42, -0.05, -0.9), //left
        "panel-diagram": SIMD3(0, -0.25, -0.6),     //low and close, in front of the molecule's diagram pane
        "panel-metal": SIMD3(0.45, -0.3, -0.75),    //low right, under the metal lattice
    ]

    //a panel you can drag: the SwiftUI view with a GrabBar on top (on top so it's always easy to reach,
    //even when the panel is low in your view). pinch + drag the bar to move the whole panel
    private func makeDraggablePanel(named name: String, view: some View, orientation: simd_quatf) -> Entity {
        let panel = Entity()
        panel.name = name
        panel.components.set(ViewAttachmentComponent(rootView:
            VStack(spacing: 10) {
                GrabBar(
                    onDrag: { roomDelta in movePanel(named: name, by: roomDelta) },
                    onEnd: { dragState.panelStartOffset = nil }
                )
                view
            }
        ))

        panel.position = (Self.panelHomes[name] ?? .zero) + (viewModel.panelOffsets[name] ?? .zero)
        panel.orientation = orientation
        return panel
    }

    //one invisible "hud" entity that follows your head, with the panels hung off it.
    //positions are in meters relative to your eyes: -z is straight ahead, -x is left, -y is down
    private func makeHUD() -> Entity {
        let hud = Entity()
        hud.name = "hud"
        hud.position = SIMD3(0, 1.4, 0) //about eye height, used until head tracking kicks in

        //left: everything (name/validate/save, delete + move toggle, atoms, bonds, notes button)
        let sidebar = makeDraggablePanel(
            named: "panel-sidebar",
            view: BuilderSidebarView(
                viewModel: viewModel,
                showsMoleculeControls: true,
                onDone: { Task { await dismissImmersiveSpace() } }, //onDisappear above reopens the home window
                onDiagramTapped: { viewModel.toggleDiagramPanel() }
            ) {
                viewModel.showNotesPanel.toggle()
            }
            .glassBackgroundEffect(),
            orientation: simd_quatf(angle: 0.4, axis: [0, 1, 0]) //turned to face you
        )
        hud.addChild(sidebar)

        //right: notes, hidden until you tap the notes button
        let notes = Entity()
        notes.name = "panel-notes"
        notes.components.set(ViewAttachmentComponent(rootView:
            NotesPanelView(viewModel: viewModel)
                .glassBackgroundEffect()
        ))
        notes.position = SIMD3(0.42, -0.02, -0.9)
        notes.orientation = simd_quatf(angle: -0.4, axis: [0, 1, 0])
        notes.isEnabled = viewModel.showNotesPanel
        hud.addChild(notes)

        //bottom middle: view diagram (Lewis / bond-line toggle + play button), hidden until you open it
        //it's closer to you (60cm) than the molecule, so the diagram's pane never ends up in front of it
        let diagram = makeDraggablePanel(
            named: "panel-diagram",
            view: DiagramPanelView(viewModel: viewModel)
                .glassBackgroundEffect(),
            orientation: simd_quatf(angle: -0.3, axis: [1, 0, 0]) //tilted up toward you
        )
        diagram.isEnabled = viewModel.showDiagramPanel
        hud.addChild(diagram)

        //low right: what metallic bonding is, for the metal lattice floating in the room (hidden until you pick a metal)
        let metal = makeDraggablePanel(
            named: "panel-metal",
            view: MetallicInfoPanel(viewModel: viewModel)
                .glassBackgroundEffect(),
            orientation: simd_quatf(angle: -0.35, axis: [0, 1, 0]) * simd_quatf(angle: -0.25, axis: [1, 0, 0])
        )
        metal.isEnabled = viewModel.metallicElement != nil
        hud.addChild(metal)

        return hud
    }
    #endif

    // MARK: - bonds

    private func lineCount(for type: BondType) -> Int {
        switch type {
        case .single: return 1
        case .double: return 2
        case .triple: return 3
        case .ionic: return SceneAssets.ionicDashes //(pieces of one dashed line, not side-by-side lines)
        }
    }

    //puts every bond cylinder between its two atoms.
    //positions = where each atom is drawn (if left out, uses where the atom entities are right now, like during a drag)
    //thickness = 1 normally, smaller while a bond fades out in the bond-line morph
    //trim = how much to cut off each end (by atom id), so bonds don't overlap a diagram label
    //facing = direction toward the viewer, so double/triple lines spread out side by side instead of lining up behind each other
    private func layoutBonds(in root: Entity, positions: [Int: SIMD3<Float>]? = nil, thickness: [Int: Float] = [:], trim: [Int: Float] = [:],
                             bondTrim: [Int: (Float, Float)] = [:],
                             facing: SIMD3<Float> = SIMD3(0, 0, 1), lineSpacing: Float = 0.018) {
        for bond in viewModel.bonds {
            let fullStart = positions?[bond.idAtom1] ?? root.findEntity(named: "atom-\(bond.idAtom1)")?.position
            let fullEnd = positions?[bond.idAtom2] ?? root.findEntity(named: "atom-\(bond.idAtom2)")?.position
            guard let fullStart, let fullEnd else { continue }
            var start = fullStart
            var end = fullEnd
            let length = simd_length(fullEnd - fullStart)
            //(a bond-specific trim, like an ionic bond clearing the dots, wins over the per-atom one)
            let cut1 = bondTrim[bond.idBond]?.0 ?? trim[bond.idAtom1] ?? 0
            let cut2 = bondTrim[bond.idBond]?.1 ?? trim[bond.idAtom2] ?? 0
            if length > cut1 + cut2 + 0.005 {
                let direction = (fullEnd - fullStart) / length
                start += direction * cut1
                end -= direction * cut2
            }
            if bond.bondType == .ionic {
                //dashed: each piece covers part of the way, with gaps in between
                let dashes = SceneAssets.ionicDashes
                for dash in 0..<dashes {
                    guard let piece = root.findEntity(named: "bond-\(bond.idBond)-\(dash)") else { continue }
                    let from = start + (end - start) * ((Float(dash) + 0.25) / Float(dashes))
                    let to = start + (end - start) * ((Float(dash) + 0.75) / Float(dashes))
                    place(piece, from: from, to: to, line: 0, of: 1, thickness: thickness[bond.idBond] ?? 1,
                          facing: facing, spacing: lineSpacing)
                }
                continue
            }
            let count = lineCount(for: bond.bondType)
            for line in 0..<count {
                if let cylinder = root.findEntity(named: "bond-\(bond.idBond)-\(line)") {
                    place(cylinder, from: start, to: end, line: line, of: count, thickness: thickness[bond.idBond] ?? 1,
                          facing: facing, spacing: lineSpacing)
                }
            }
        }
    }

    private func place(_ cylinder: Entity, from start: SIMD3<Float>, to end: SIMD3<Float>, line: Int, of count: Int, thickness: Float = 1,
                       facing: SIMD3<Float> = SIMD3(0, 0, 1), spacing: Float = 0.018) {
        let delta = end - start
        let distance = simd_length(delta)
        guard distance > 0.0001, thickness > 0.001 else {
            cylinder.isEnabled = false // atoms on top of each other (or the bond faded out), nothing to draw
            return
        }
        cylinder.isEnabled = true
        let direction = delta / distance
        let up = SIMD3<Float>(0, 1, 0)
        if simd_dot(up, direction) < -0.9999 {
            cylinder.orientation = simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0))
        } else {
            cylinder.orientation = simd_quatf(from: up, to: direction)
        }

        //direction sideways to the bond (as seen from `facing`), used to space out double/triple bond lines.
        //it's perpendicular to both the bond and the direction toward you, so the lines sit side by side
        var side = simd_cross(direction, facing)
        if simd_length(side) < 0.001 {
            side = simd_cross(direction, SIMD3(0, 1, 0)) //bond points straight at you: any sideways works
        }
        if simd_length(side) < 0.001 {
            side = simd_cross(direction, SIMD3(1, 0, 0))
        }
        side = simd_normalize(side)

        let offset = (Float(line) - Float(count - 1) / 2) * spacing
        cylinder.position = (start + end) / 2 + side * offset
        //the mesh is 1m tall, so this makes it exactly as long as the bond
        cylinder.scale = SIMD3(thickness, distance, thickness)
    }
}
