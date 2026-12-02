//
//  DiagramView.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 10/27/26.
//the "Diagram" tab on iPhone / iPad / Mac. pick Lewis or bond-line and your 2D drawing
//slides into that diagram (and you can hit replay to watch it again).
//the flat layouts come from the backend (RDKit) after a successful validate.

import SwiftUI

struct DiagramView: View {
    @ObservedObject var viewModel: MoleculeBuilderVM

    @State private var morphStart = Date() //when the current morph started playing
    private let duration: Double = 1.4
    @State private var showingIons = false //the "Ions" tab: replays the electron transfer for ionic compounds

    //the tabs at the top: Lewis and Bond-line morph the molecule, Ions plays the electron transfer
    private enum Tab: String, CaseIterable, Identifiable {
        case lewis = "Lewis"
        case bondLine = "Bond-line"
        case ions = "Ions"
        var id: String { rawValue }
    }

    private var tabs: [Tab] {
        viewModel.hasIonicBonds ? Tab.allCases : [.lewis, .bondLine] //"Ions" only when there's an ionic bond
    }

    private var isShowingIons: Bool {
        showingIons && viewModel.hasIonicBonds
    }

    private var selectedTab: Binding<Tab> {
        Binding(
            get: { isShowingIons ? .ions : (viewModel.diagramKind == .lewis ? .lewis : .bondLine) },
            set: { tab in
                switch tab {
                case .ions:
                    showingIons = true
                    morphStart = Date()
                case .lewis:
                    showingIons = false
                    viewModel.diagramKind = .lewis
                case .bondLine:
                    showingIons = false
                    viewModel.diagramKind = .bondLine
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Diagram", selection: selectedTab) {
                    ForEach(tabs) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: tabs.count == 3 ? 320 : 240)

                Button {
                    morphStart = Date() //replay
                } label: {
                    Label("Replay", systemImage: "play.fill")
                }
                .disabled(!viewModel.canShowDiagram && !isShowingIons)
            }

            AxialEquatorialControls(viewModel: viewModel) //only shows up for chair cyclohexane
                .frame(maxWidth: 400)


            if isShowingIons, let formation = viewModel.ionFormation() {
                //(works before validating too: it only needs the ionic bonds and charges)
                IonFormationView(formation: formation, start: morphStart)
                    .padding(.bottom, 8)
            } else if let layouts = viewModel.currentDiagram, viewModel.canShowDiagram {
                //redraws every frame; progress goes 0 -> 1 over `duration` seconds after morphStart
                TimelineView(.animation) { timeline in
                    let elapsed = timeline.date.timeIntervalSince(morphStart)
                    let t = min(1, max(0, elapsed / duration))
                    DiagramDrawing(
                        atoms: viewModel.atoms,
                        bonds: viewModel.bonds,
                        layouts: layouts,
                        kind: viewModel.diagramKind,
                        progress: t * t * (3 - 2 * t), //smoothstep: starts and ends gently
                        keptHydrogens: viewModel.keptHydrogenIDs,
                        highlights: highlights
                    )
                }
            } else {
                //diagrams come from the backend, which needs a molecule that passed validation
                ContentUnavailableView(
                    "No diagram yet",
                    systemImage: "square.on.circle",
                    description: Text("Validate your molecule first, then come back to this tab.")
                )
            }
        }
        .onAppear { morphStart = Date() }                          //play when you open the tab
        .onChange(of: viewModel.diagramKind) { morphStart = Date() } //and when you switch Lewis <-> bond-line
        .onChange(of: viewModel.showAxialEquatorial) { _, isOn in
            if isOn { morphStart = Date() } //turning on axial/equatorial replays the morph with them kept in
        }
        .onChange(of: viewModel.selectedConformer) {
            //replay once the molecule has finished gliding into the new shape
            Task {
                try? await Task.sleep(for: .milliseconds(850))
                morphStart = Date()
            }
        }
    }
}

extension DiagramView {
    //which bonds get colored (bond id -> axial or equatorial), from the checkboxes
    fileprivate var highlights: [Int: AxialKind] {
        var result: [Int: AxialKind] = [:]
        for bond in viewModel.bonds {
            if let kind = viewModel.highlight(for: bond) { result[bond.idBond] = kind }
        }
        return result
    }
}

//draws one frame of the morph: progress 0 = your 2D drawing, 1 = the finished diagram
private struct DiagramDrawing: View {
    let atoms: [Atom]
    let bonds: [Bond]
    let layouts: DiagramLayouts
    let kind: DiagramKind
    let progress: Double
    var keptHydrogens: Set<Int> = []      //ring H's that stay in bond-line (axial/equatorial switch is on)
    var highlights: [Int: AxialKind] = [:] //bonds colored by the "Show axial" / "Show equatorial" checkboxes

    private let atomRadius: CGFloat = 20 //same size as the 2D view's atoms

    var body: some View {
        Canvas { context, size in
            let p = CGFloat(progress)
            let start = fitDrawing(in: size)
            let end = fitDiagram(in: size)
            let skeletal = Dictionary(uniqueKeysWithValues: layouts.skeletal.map { ($0.atomId, $0) })
            //everything that's still in the bond-line drawing (the skeleton + any kept H's)
            let bondLineIDs = Set(skeletal.keys).union(keptHydrogens)

            //where each atom is drawn this frame
            var shown: [Int: CGPoint] = [:]
            for atom in atoms {
                guard let a = start[atom.idAtom], let b = end[atom.idAtom] else { continue }
                shown[atom.idAtom] = CGPoint(x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p)
            }

            // bonds (bonds to hydrogens fade out in bond-line)
            for bond in bonds {
                guard let a = shown[bond.idAtom1], let b = shown[bond.idAtom2] else { continue }
                var opacity: CGFloat = 1
                if kind == .bondLine && !(bondLineIDs.contains(bond.idAtom1) && bondLineIDs.contains(bond.idAtom2)) {
                    opacity = 1 - p
                }
                //chair/boat drawings: the closest bonds get bolder as it flattens (the textbook bold front edge)
                var width: CGFloat = 3
                if let closeness = layouts.closeness(of: bond, kind: kind) {
                    width = 3 * (1 - p) + (2 + 3 * CGFloat(closeness * closeness)) * p //2pt at the back, 5pt at the front
                }
                //axial/equatorial highlight: that color, a bit thicker so it stands out
                var color = Color.gray
                if let highlight = highlights[bond.idBond] {
                    color = Color(red: highlight.rgb.red, green: highlight.rgb.green, blue: highlight.rgb.blue)
                    width += 1.5
                }
                drawBond(from: a, to: b, type: bond.bondType, opacity: opacity, width: width, color: color, in: &context)
            }

            // atoms: the colored balls shrink away and the diagram's labels fade in
            let labelOpacity = max(0, (p - 0.5) * 2) //0 until halfway, 1 at the end

            //bond-line: a carbon in a straight line (C=C=C, C≡C) has no corner, so it gets a dot
            //(like in textbooks) instead of vanishing
            if kind == .bondLine && labelOpacity > 0 {
                var dotContext = context
                dotContext.opacity = Double(labelOpacity)
                for point in layouts.skeletal where point.straight == true {
                    guard let spot = shown[point.atomId] else { continue }
                    let r: CGFloat = 5
                    dotContext.fill(Path(ellipseIn: CGRect(x: spot.x - r, y: spot.y - r, width: r * 2, height: r * 2)),
                                    with: .color(.gray))
                }
            }
            for atom in atoms {
                guard let point = shown[atom.idAtom] else { continue }

                let ballRadius = atomRadius * (1 - p)
                if ballRadius > 0.5 {
                    let ball = Path(ellipseIn: CGRect(x: point.x - ballRadius, y: point.y - ballRadius, width: ballRadius * 2, height: ballRadius * 2))
                    context.fill(ball, with: .color(Elements.color(for: atom.name)))
                    context.stroke(ball, with: .color(.gray.opacity(0.6)), lineWidth: 1)
                    //the ball's own symbol fades out with it
                    var faded = context
                    faded.opacity = Double(1 - p)
                    faded.draw(Text(Elements.label(for: atom)).font(.headline).foregroundStyle(Elements.labelColor(for: atom.name)), at: point)
                }

                //the diagram's label: every atom in Lewis, only non-carbon atoms (with their H's) in bond-line
                let label: String?
                switch kind {
                case .lewis:
                    label = Elements.label(for: atom) //with its charge: Na⁺, Cl⁻
                case .bondLine:
                    if keptHydrogens.contains(atom.idAtom) {
                        label = "H" //kept so you can see its axial/equatorial bond
                    } else if (atom.name != "C" || atom.charge != 0), let skeletalPoint = skeletal[atom.idAtom] {
                        //charged atoms are always written, even carbons
                        label = atom.name + hydrogenSuffix(skeletalPoint.hydrogens ?? 0) + Elements.chargeText(atom.charge)
                    } else {
                        label = nil
                    }
                }
                if let label, labelOpacity > 0 {
                    var labelContext = context
                    labelContext.opacity = Double(labelOpacity)
                    //a patch of background behind the letters so bond lines don't run through them
                    let patch = Path(ellipseIn: CGRect(x: point.x - 13, y: point.y - 13, width: 26, height: 26))
                    labelContext.fill(patch, with: .style(.background))
                    labelContext.draw(Text(label).font(.title3.bold()).foregroundStyle(.primary), at: point)
                }
            }

            // Lewis structures show every atom's lone pairs + unpaired electrons
            if kind == .lewis && labelOpacity > 0 {
                var dotContext = context
                dotContext.opacity = Double(labelOpacity)
                drawElectrons(shown: shown, in: &dotContext)
            }
        }
    }

    // MARK: - fitting both layouts into the view

    //your 2D drawing (same view as the 2D tab: x right, y up, z ignored)
    private func fitDrawing(in size: CGSize) -> [Int: CGPoint] {
        let points = atoms.map { (id: $0.idAtom, x: CGFloat($0.xcoord), y: CGFloat($0.ycoord)) }
        return fit(points, in: size, maxScale: 1000) //1000 points per meter, like the 2D view
    }

    //the backend's flat diagram; anything it leaves out (H's in bond-line) sits on the atom it's bonded to
    private func fitDiagram(in size: CGSize) -> [Int: CGPoint] {
        var layout = kind == .lewis ? layouts.lewis : layouts.skeletal
        if kind == .bondLine {
            //kept H's: the Lewis drawing has their spots (chair drawings use the same view for both)
            layout += layouts.lewis.filter { keptHydrogens.contains($0.atomId) }
        }
        var fitted = fit(layout.map { (id: $0.atomId, x: CGFloat($0.x), y: CGFloat($0.y)) }, in: size, maxScale: 60)
        for atom in atoms where fitted[atom.idAtom] == nil {
            let neighbor = bonds.compactMap { bond -> Int? in
                if bond.idAtom1 == atom.idAtom { return bond.idAtom2 }
                if bond.idAtom2 == atom.idAtom { return bond.idAtom1 }
                return nil
            }.first { fitted[$0] != nil }
            fitted[atom.idAtom] = neighbor.flatMap { fitted[$0] } ?? CGPoint(x: size.width / 2, y: size.height / 2)
        }
        return fitted
    }

    //centers the points in the view and zooms so they fit (but never bigger than maxScale)
    private func fit(_ points: [(id: Int, x: CGFloat, y: CGFloat)], in size: CGSize, maxScale: CGFloat) -> [Int: CGPoint] {
        guard !points.isEmpty else { return [:] }
        let margin: CGFloat = 40
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        let usableWidth = max(1, size.width - margin * 2)
        let usableHeight = max(1, size.height - margin * 2)
        let scale = min(
            maxScale,
            maxX > minX ? usableWidth / (maxX - minX) : maxScale,
            maxY > minY ? usableHeight / (maxY - minY) : maxScale
        )
        let centerX = (minX + maxX) / 2, centerY = (minY + maxY) / 2
        var result: [Int: CGPoint] = [:]
        for point in points {
            result[point.id] = CGPoint(
                x: size.width / 2 + (point.x - centerX) * scale,
                y: size.height / 2 - (point.y - centerY) * scale //y goes up in the molecule, down on screen
            )
        }
        return result
    }

    // MARK: - drawing pieces

    private func drawBond(from start: CGPoint, to end: CGPoint, type: BondType, opacity: CGFloat, width: CGFloat = 3,
                          color: Color = .gray, in context: inout GraphicsContext) {
        guard opacity > 0.01 else { return }
        let dx = end.x - start.x, dy = end.y - start.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0.5 else { return }
        let side = CGPoint(x: -dy / length, y: dx / length) //sideways, to space out double/triple lines
        //(ionic bonds have order 0, so no line: Lewis diagrams show ions side by side instead)
        let count = ElectronLayout.bondOrder(type)
        for line in 0..<count {
            let offset = (CGFloat(line) - CGFloat(count - 1) / 2) * 6
            var path = Path()
            path.move(to: CGPoint(x: start.x + side.x * offset, y: start.y + side.y * offset))
            path.addLine(to: CGPoint(x: end.x + side.x * offset, y: end.y + side.y * offset))
            context.stroke(path, with: .color(color.opacity(Double(opacity))), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }

    private func drawElectrons(shown: [Int: CGPoint], in context: inout GraphicsContext) {
        for atom in atoms {
            guard let point = shown[atom.idAtom],
                  let electrons = ElectronLayout.count(for: atom, bonds: bonds),
                  !electrons.isEmpty else { continue }
            let center = SIMD3<Float>(Float(point.x), Float(point.y), 0)
            let bondDirections: [SIMD3<Float>] = bonds.compactMap { bond in
                //only covalent bonds take up a side: an ionic bond shares no electrons, so Cl- keeps all 4 (:Cl:)
                guard bond.bondType != .ionic else { return nil }
                let otherID: Int
                if bond.idAtom1 == atom.idAtom {
                    otherID = bond.idAtom2
                } else if bond.idAtom2 == atom.idAtom {
                    otherID = bond.idAtom1
                } else {
                    return nil //this bond isn't attached to this atom
                }
                guard let other = shown[otherID] else { return nil }
                return SIMD3(Float(other.x), Float(other.y), 0) - center
            }
            let distance: Float = 19
            //wider labels ("Cl⁻", "NH₂") need the left/right dots pushed out so they don't sit on the letters
            let push = Float(max(0, Elements.label(for: atom).count - 1)) * 5
            let dots = ElectronLayout.dotPositions(
                center: center,
                bondDirections: bondDirections,
                electrons: electrons,
                distance: distance,
                pairSpacing: 8,
                candidates: ElectronLayout.screenDirections,
                sideways: SIMD3(0, 0, 1)
            ).map { spot -> SIMD3<Float> in
                let sideways = spot.x - center.x
                guard abs(sideways) > distance * 0.5 else { return spot }
                return spot + SIMD3(sideways > 0 ? push : -push, 0, 0)
            }
            for dot in dots {
                //plain dots, the same color as the letters, like a textbook Lewis structure
                let r: CGFloat = 3
                let circle = Path(ellipseIn: CGRect(x: CGFloat(dot.x) - r, y: CGFloat(dot.y) - r, width: r * 2, height: r * 2))
                context.fill(circle, with: .color(.primary))
            }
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
}
