//
//  MetallicBondingView.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 12/3/26.
//
//metallic bonding: a block of a metal's + ions in its real crystal pattern, with a "sea" of
//electrons drifting between them. each atom gives its outer electrons to the sea (Na gives 1,
//Mg 2, Al 3), and the sea holds all the + ions together. the electrons aren't tied to any one
//atom, which is why metals conduct electricity and bend instead of shattering.
//
//iPhone / iPad / Mac: opens as a sheet you can spin and zoom.
//Vision Pro: the lattice floats in the room next to your molecule (Molecule3DView), with the
//info card (MetallicInfoView) as a floating panel.

import SwiftUI
import RealityKit

// MARK: - crystal patterns

//how a metal's atoms stack in a solid (at room temperature)
enum CrystalPattern {
    case bodyCentered  //a cube with one atom in the middle (Na, K, Fe, Cr, W)
    case faceCentered  //a cube with one atom in the middle of each face (Cu, Al, Ag, Au, Ni)
    case hexagonal     //layers of hexagons stacked ABAB (Mg, Zn, Ti, Co)
    case simple        //metals with unusual patterns (like Mn, Ga, Sn, Hg): shown as a plain cube

    var name: String {
        switch self {
        case .bodyCentered: return "body-centered cubic"
        case .faceCentered: return "face-centered cubic"
        case .hexagonal: return "hexagonal close-packed"
        case .simple: return "simplified cube"
        }
    }

    var explanation: String {
        switch self {
        case .bodyCentered: return "Each cube of atoms has one more atom right in its center."
        case .faceCentered: return "Each cube of atoms has one more atom in the middle of every face. This packs atoms as tightly as possible."
        case .hexagonal: return "Layers of atoms arranged in hexagons, each layer sitting in the dips of the one below. This also packs atoms as tightly as possible."
        case .simple: return "This metal's real pattern is unusual, so it's shown as a simple cube here."
        }
    }

    static func of(_ symbol: String) -> CrystalPattern {
        switch symbol {
        case "Li", "Na", "K", "Rb", "Cs", "Fr", "Ba", "Ra", "V", "Cr", "Fe", "Nb", "Mo", "Ta", "W", "Eu":
            return .bodyCentered
        case "Al", "Ca", "Sr", "Ni", "Cu", "Pd", "Ag", "Pt", "Au", "Pb", "Rh", "Ir", "Ce", "Yb", "Th", "Ac":
            return .faceCentered
        case "Be", "Mg", "Sc", "Ti", "Co", "Zn", "Y", "Zr", "Tc", "Ru", "Cd", "Hf", "Re", "Os", "Tl",
             "La", "Gd", "Tb", "Dy", "Ho", "Er", "Tm", "Lu", "Pr", "Nd":
            return .hexagonal
        default:
            return .simple
        }
    }

    //where the atoms go, in "spacing" units (1 = one cube edge), centered on (0,0,0)
    func positions() -> [SIMD3<Float>] {
        var points: [SIMD3<Float>] = []
        switch self {
        case .bodyCentered, .faceCentered, .simple:
            //walk a grid in half steps across 2 x 2 x 2 cubes and keep the points this pattern uses
            let cubes = 2
            for x in 0...(cubes * 2) {
                for y in 0...(cubes * 2) {
                    for z in 0...(cubes * 2) {
                        let odd = [x, y, z].filter { $0 % 2 == 1 }.count
                        let keep: Bool
                        switch self {
                        case .bodyCentered: keep = odd == 0 || odd == 3 //corners + cube centers
                        case .faceCentered: keep = odd == 0 || odd == 2 //corners + face centers
                        default: keep = odd == 0                        //corners only
                        }
                        if keep { points.append(SIMD3(Float(x), Float(y), Float(z)) / 2) }
                    }
                }
            }
        case .hexagonal:
            //3 layers (A B A) of a 3 x 3 triangle grid. layer B sits in the dips of layer A
            let rowHeight = Float(3).squareRoot() / 2
            let layerGap = Float(1.633) / 2 //the real height-to-width ratio of hexagonal packing
            for layer in 0..<3 {
                let shift: SIMD2<Float> = layer % 2 == 0 ? .zero : SIMD2(0.5, rowHeight / 3)
                for row in 0..<3 {
                    for column in 0..<3 {
                        let x = Float(column) + Float(row) * 0.5 + shift.x
                        let z = Float(row) * rowHeight + shift.y
                        points.append(SIMD3(x, Float(layer) * layerGap, z))
                    }
                }
            }
        }
        //center the block on (0,0,0)
        let low = points.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }
        let high = points.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) }
        let middle = (low + high) / 2
        return points.map { $0 - middle }
    }
}

// MARK: - the 3D lattice

enum MetalLattice {
    //how many electrons each atom puts into the sea: its usual + charge (Na 1, Mg 2, Al 3, Fe 2...)
    static func electronsPerAtom(_ symbol: String) -> Int {
        max(1, Elements.usualCationCharge(symbol))
    }

    //the block of ions plus its electron sea. `spacing` = one cube edge, in meters
    static func make(_ symbol: String, spacing: Float) -> Entity {
        let lattice = Entity()
        lattice.name = "metal-lattice"
        let pattern = CrystalPattern.of(symbol)
        let ionSpots = pattern.positions().map { $0 * spacing }

        //the + ions: shiny metal balls, a bit smaller than touching so you can see the electrons between them
        let rgb = Elements.rgb(for: symbol)
        let ionMesh = MeshResource.generateSphere(radius: spacing * 0.2)
        let ionMaterial = SimpleMaterial(
            color: SimpleMaterial.Color(red: CGFloat(rgb.red), green: CGFloat(rgb.green), blue: CGFloat(rgb.blue), alpha: 1),
            roughness: 0.25,
            isMetallic: true
        )
        for spot in ionSpots {
            let ion = ModelEntity(mesh: ionMesh, materials: [ionMaterial])
            ion.name = "ion"
            ion.position = spot
            lattice.addChild(ion)
        }

        //the electron sea: each atom's outer electrons, as small glowing dots wandering around the ions
        //(capped so big blocks of Al don't get slow)
        let count = min(ionSpots.count * electronsPerAtom(symbol), 160)
        let electronMesh = MeshResource.generateSphere(radius: spacing * 0.045)
        let electronMaterial = UnlitMaterial(color: SimpleMaterial.Color(red: 1.0, green: 0.85, blue: 0.2, alpha: 1))
        let sea = Entity()
        sea.name = "electron-sea"
        for _ in 0..<count {
            let electron = ModelEntity(mesh: electronMesh, materials: [electronMaterial])
            electron.position = randomOpenSpot(near: ionSpots.randomElement() ?? .zero, ions: ionSpots, spacing: spacing)
            sea.addChild(electron)
        }
        lattice.addChild(sea)
        return lattice
    }

    //starts the electrons wandering. it keeps going until the lattice is taken out of the scene
    @MainActor
    static func startElectronSea(in lattice: Entity, spacing: Float) {
        guard let sea = lattice.findEntity(named: "electron-sea") else { return }
        let ionSpots = lattice.children.filter { $0.name == "ion" }.map(\.position)
        let step: Double = 0.7 //seconds per little hop
        Task { @MainActor in
            var wasShown = false
            var waited = 0
            while true {
                //stop once it's been taken out of the scene (sheet closed, or a different metal picked)
                if lattice.scene != nil {
                    wasShown = true
                } else if wasShown || waited > 20 {
                    break
                } else {
                    waited += 1 //not in the scene yet: give it a moment
                }
                for electron in sea.children {
                    var target = electron.transform
                    target.translation = randomOpenSpot(near: electron.position, ions: ionSpots, spacing: spacing)
                    electron.move(to: target, relativeTo: sea, duration: step, timingFunction: .easeInOut)
                }
                try? await Task.sleep(for: .seconds(step))
            }
        }
    }

    //a random spot a short hop away, inside the block, and not inside an ion
    private static func randomOpenSpot(near start: SIMD3<Float>, ions: [SIMD3<Float>], spacing: Float) -> SIMD3<Float> {
        let low = ions.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) } - spacing * 0.15
        let high = ions.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) } + spacing * 0.15
        var best = start
        for _ in 0..<6 {
            let hop = SIMD3<Float>(.random(in: -1...1), .random(in: -1...1), .random(in: -1...1)) * spacing * 0.35
            let spot = simd_clamp(start + hop, low, high)
            let closestIon = ions.map { simd_distance($0, spot) }.min() ?? .infinity
            if closestIon > spacing * 0.27 { return spot } //clear of the ion's surface
            best = spot
        }
        return best
    }
}

// MARK: - the info card

struct MetallicInfoView: View {
    let symbol: String
    var onClose: (() -> Void)? = nil

    private var element: ElementInfo? { Elements.info(for: symbol) }
    private var pattern: CrystalPattern { CrystalPattern.of(symbol) }
    private var given: Int { MetalLattice.electronsPerAtom(symbol) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Metallic bonding: \(element?.name ?? symbol)")
                    .font(.title3.bold())
                Spacer()
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                }
            }

            Label {
                Text("The \((element?.name ?? symbol).lowercased()) atoms become **\(symbol)\(Elements.chargeText(given))** ions, and the floating yellow dots are the electrons that are shared between all of the atoms.")
            } icon: {
                Circle().fill(Color(red: 1.0, green: 0.85, blue: 0.2)).frame(width: 12, height: 12)
            }

            Text(pattern.name.capitalized)
                .font(.headline)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

//"Save to my molecules" (turns into "Saved" once it's in the database)
struct SaveMetalButton: View {
    @ObservedObject var viewModel: MoleculeBuilderVM
    let symbol: String

    var body: some View {
        let isSaved = viewModel.savedMetal == symbol
        Button {
            viewModel.saveMetal(symbol)
        } label: {
            if viewModel.isSavingMetal {
                Label("Saving...", systemImage: "hourglass")
            } else if isSaved {
                Label("Saved to my molecules", systemImage: "checkmark")
            } else {
                Label("Save to my molecules", systemImage: "square.and.arrow.down")
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(isSaved || viewModel.isSavingMetal)
    }
}

//vision pro's floating version: watches the view model, so it updates when you pick a different metal
struct MetallicInfoPanel: View {
    @ObservedObject var viewModel: MoleculeBuilderVM

    var body: some View {
        let symbol = viewModel.metallicElement ?? "Na"
        VStack(alignment: .leading, spacing: 12) {
            MetallicInfoView(symbol: symbol, onClose: { viewModel.closeMetallicBonding() })
            SaveMetalButton(viewModel: viewModel, symbol: symbol)
            if !viewModel.statusMessage.isEmpty {
                Text(viewModel.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

// MARK: - iPhone / iPad / Mac sheet

struct MetallicBondingSheet: View {
    @ObservedObject var viewModel: MoleculeBuilderVM
    let symbol: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    RealityView { content in
                        let spacing: Float = 0.09
                        let lattice = MetalLattice.make(symbol, spacing: spacing)
                        content.add(lattice)
                        MetalLattice.startElectronSea(in: lattice, spacing: spacing)
                    }
                    #if !os(visionOS)
                    .realityViewCameraControls(.orbit) //drag to spin, pinch / scroll to zoom
                    #endif
                    .frame(height: 340)
                    .background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))

                    Text("Drag to turn it, pinch to zoom")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    MetallicInfoView(symbol: symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    SaveMetalButton(viewModel: viewModel, symbol: symbol)
                }
                .padding()
            }
            .navigationTitle("Metallic bonding")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 600)
        #endif
    }
}

#Preview {
    MetallicBondingSheet(viewModel: MoleculeBuilderVM(), symbol: "Na")
}
