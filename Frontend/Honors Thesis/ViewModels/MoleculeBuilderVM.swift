//
//  MoleculeBuilderVM.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 9/22/26.
//

import SwiftUI
import Combine
import simd //vector math for placing the new hydrogens

// tracks where the molecule is in the validate -> save flow
enum ValidationState: Equatable {
    case notChecked            //like if something changed since the last validate
    case valid                 //like if it passed validation sosave is unlocked
    case invalid(String)       //failed and the string says why
}

//what a drag moves
//either just the atom you grabbed or everything bonded to it
enum MoveMode: String, CaseIterable, Identifiable {
    case atom = "Atom"
    case molecule = "Whole molecule"
    var id: String { rawValue }
}

//which flat diagram the molecule turns into
enum DiagramKind: String, CaseIterable, Identifiable {
    case lewis = "Lewis"
    case bondLine = "Bond-line"
    var id: String { rawValue }
}

class MoleculeBuilderVM: ObservableObject {
    static let immersiveSpaceID = "MoleculeSpace" //this is the name of the floating in the room space
    static let mainWindowID = "main" //the home page window, so vision pro can close/reopen it

    @Published var atoms: [Atom] = [] //im initializing a list of Atom objects and it's starting off empty
    @Published var bonds: [Bond] = []
    @Published var selectedBondType: BondType? = nil //initializing a variable tracking which bond type im using and rn its none
    @Published var selectedAtomIDsForBonding: [Int] = [] // m initializing a list of all of the atom ids that im gonna bebonding and its empty rn
    @Published var validationState: ValidationState = .notChecked
    #if os(visionOS)
    @Published var statusMessage: String = "Tap an element to add it, then grab it to move it"
    #else
    @Published var statusMessage: String = "Drag an element into the space to start"
    #endif
    @Published var moveMode: MoveMode = .atom
    // set by the floating space itself when it really appears/disappears, so the button can't lie
    @Published var isSpaceOpen = false
    @Published var moleculeName = ""
    @Published var isSaving = false
    @Published var isLoading = false
    @Published var notes: [MolNote] = [] //this molecule's notes (saved ones and ones waiting for the first save)
    @Published var savedMoleculeID: Int? = nil //nil  if it's never saved so save makes a new molecule
    @Published var isValidating = false
    @Published var isAddingHydrogens = false
    @Published var problemAtomIDs: Set<Int> = [] //atoms the backend flagged, so the view can highlight them
    private var validationRun = 0 //bumps on every edit so an old result can't unlock save
    @Published var isDeleteMode = false //when on, tapping an atom or bond removes it
    @Published var chargeTool: Int? = nil
    //"Metallic" mode: tapping a metal atom shows its metallic bonding (the electron sea)
    @Published var isMetallicMode = false
    //which metal's metallic bonding is showing right now (nil = closed)
    @Published var metallicElement: String? = nil
    //which metal has been saved to the database this session (or was opened from Home), so its Save button says "Saved"
    @Published var savedMetal: String? = nil
    @Published var isSavingMetal = false
    //the electron-transfer animation that pops up right after you make an ionic bond (nil = not showing)
    @Published var ionFormationPopup: IonFormation? = nil //+1 or -1 when the "+" / "-" charge tool is on: tapping an atom changes its charge
    @Published var showNotesPanel = false //the notes panel next to the sidebar (vision pro)

    // MARK: diagrams + electrons
    @Published var showElectrons = false //draw lone pairs / unpaired electrons on every atom
    @Published var diagramLayouts: DiagramLayouts? = nil //from the backend after a successful validate
    @Published var diagramKind: DiagramKind = .lewis
    @Published var showDiagramPanel = false //the "view diagram" panel (vision pro)
    @Published var panelOffsets: [String: SIMD3<Float>] = [:] //how far you've dragged each floating panel from its home spot (by panel name)
    //how far the floating molecule has morphed: 0 = normal 3D molecule, 1 = flat diagram
    @Published var diagramProgress: Double = 0

    // MARK: axial + equatorial bonds (chair cyclohexane)
    //turning this on plays the diagram and keeps the ring's axial/equatorial bonds (and their H's) in it,
    //even in bond-line, where H's normally disappear
    @Published var showAxialEquatorial = false {
        didSet {
            #if os(visionOS)
            //vision pro: flatten the floating molecule right away (iPad/Mac's Diagram tab replays on its own)
            if showAxialEquatorial && !oldValue && canShowAxialEquatorial { playDiagram() }
            #endif
        }
    }
    @Published var highlightAxial = false      //"Show axial": color the axial bonds
    @Published var highlightEquatorial = false //"Show equatorial": color the equatorial bonds

    // MARK: shapes (conformers)
    @Published var conformers: [Conformer] = [] //from the backend after a successful validate, most stable first
    @Published var selectedConformer = 0        //which one the molecule is showing right now
    private var shapeTask: Task<Void, Never>?
    private var morphTask: Task<Void, Never>?

    //database rows that currently hold this molecule's atoms/bonds so saving again can replace them instead of making a duplicate molecule
    private var savedAtomDBIDs: [Int] = []
    private var savedBondDBIDs: [Int] = []

    //whoever is logged in (ContentView sets this from AuthManager; 0 = nobody)
    var currentUserID = 0

    //this is just for now bc my frontend isn't connected to my backend yet
    private var nextAtomID = 1
    private var nextBondID = 1
    //ionic bonds made in this session remember the electrons they moved, so deleting the bond can undo it
    private var ionicTransfers: [Int: IonicPlan] = [:]

    //save only works after a successful validate
    var canSave: Bool {
        validationState == .valid && !isSaving
    }

    //the "Add missing hydrogens" button: any time there's a molecule that hasn't passed validation yet
    //(before or after validating). a valid molecule has nothing missing, so it hides then
    var canAddHydrogens: Bool {
        !atoms.isEmpty && validationState != .valid
    }

    //structure info only makes sense for a molecule that passed validation
    var canSeeInfo: Bool {
        validationState == .valid
    }

    //diagrams need a validated molecule, since the backend works out the flat layout
    var canShowDiagram: Bool {
        validationState == .valid && diagramLayouts != nil
    }

    //while it's morphed (even partway) you can't edit, so taps and drags are ignored
    var isShowingDiagram: Bool {
        diagramProgress > 0
    }

    // MARK: - diagrams

    //play button: morph the molecule into the chosen diagram
    func playDiagram() {
        guard canShowDiagram else {
            statusMessage = "Validate your molecule first to see its diagrams"
            return
        }
        animateDiagram(to: 1)
        statusMessage = "Morphing into the \(diagramKind.rawValue.lowercased()) structure"
    }

    //back to the normal 3D molecule
    func morphBackTo3D() {
        animateDiagram(to: 0)
    }

    func toggleDiagramPanel() {
        showDiagramPanel.toggle()
        if !showDiagramPanel { morphBackTo3D() } //closing the panel puts the molecule back
    }

    //slides diagramProgress to the target over ~1.6s (eased so it starts and ends gently)
    private func animateDiagram(to target: Double, duration: Double = 1.6) {
        morphTask?.cancel()
        let start = diagramProgress
        guard start != target else { return }
        morphTask = Task {
            let startTime = Date()
            while !Task.isCancelled {
                let t = min(1, Date().timeIntervalSince(startTime) / (duration * abs(target - start)))
                let eased = t * t * (3 - 2 * t) //smoothstep
                diagramProgress = start + (target - start) * eased
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16)) //~60 frames a second
            }
        }
    }

    //snap straight back to 3D with no animation (used when the molecule changes)
    private func resetDiagram() {
        morphTask?.cancel()
        morphTask = nil
        diagramProgress = 0
        diagramLayouts = nil
        shapeTask?.cancel()
        shapeTask = nil
        conformers = [] //the shapes were for the old molecule too
        selectedConformer = 0
    }

    // MARK: - axial + equatorial

    //only chairs have axial/equatorial bonds (the backend sends them for chair-shaped 6-rings like cyclohexane)
    var canShowAxialEquatorial: Bool {
        canShowDiagram && !(currentDiagram?.axialEquatorial ?? []).isEmpty
    }

    //the molecule has a chair, just not the shape you're looking at (like a twist-boat)
    var hasChairInAnotherShape: Bool {
        canShowDiagram && !canShowAxialEquatorial
            && conformers.contains { !($0.diagram?.axialEquatorial ?? []).isEmpty }
    }

    private var axialEquatorialIsOn: Bool {
        showAxialEquatorial && canShowAxialEquatorial
    }

    //which color a bond gets right now: nil = normal gray
    func highlight(for bond: Bond) -> AxialKind? {
        guard axialEquatorialIsOn, let kind = currentDiagram?.axialKind(of: bond) else { return nil }
        switch kind {
        case .axial: return highlightAxial ? .axial : nil
        case .equatorial: return highlightEquatorial ? .equatorial : nil
        }
    }

    //the H's on the ring that stay in the bond-line diagram so you can still see their axial/equatorial bonds
    var keptHydrogenIDs: Set<Int> {
        guard axialEquatorialIsOn, let list = currentDiagram?.axialEquatorial else { return [] }
        let hydrogens = Set(atoms.filter { $0.name == "H" }.map(\.idAtom))
        return Set(list.map(\.otherAtom)).intersection(hydrogens)
    }

    // MARK: - shapes

    var hasMultipleShapes: Bool { conformers.count > 1 }

    //the diagram for the shape you're looking at: its own chair/boat drawing if it has one,
    //otherwise the molecule's normal flat diagram
    var currentDiagram: DiagramLayouts? {
        if conformers.indices.contains(selectedConformer), let own = conformers[selectedConformer].diagram {
            return own
        }
        return diagramLayouts
    }

    //switch to another stable shape: the atoms glide from where they are into the new shape
    func selectConformer(_ index: Int) {
        guard conformers.indices.contains(index) else { return }
        //if the diagram is up (vision pro), go back to 3D, glide into the new shape, then replay the diagram
        let replayDiagram = isShowingDiagram
        if replayDiagram {
            morphTask?.cancel()
            diagramProgress = 0
        }
        selectedConformer = index
        animateAtoms(to: geometryTargets(conformers[index].positions))
        statusMessage = "Showing \(conformers[index].label)"
        if replayDiagram {
            Task {
                try? await Task.sleep(for: .milliseconds(850)) //right after the 0.8s glide finishes
                guard selectedConformer == index else { return } //they picked another one in the meantime
                playDiagram()
            }
        }
    }

    func nextConformer() {
        guard hasMultipleShapes else { return }
        selectConformer((selectedConformer + 1) % conformers.count)
    }

    func previousConformer() {
        guard hasMultipleShapes else { return }
        selectConformer((selectedConformer - 1 + conformers.count) % conformers.count)
    }

    //slides every atom from where it is now to its target over ~0.8s (eased)
    private func animateAtoms(to targets: [Int: SIMD3<Float>], duration: Double = 0.8) {
        shapeTask?.cancel()
        let starts = Dictionary(uniqueKeysWithValues: atoms.map { ($0.idAtom, SIMD3($0.xcoord, $0.ycoord, $0.zcoord)) })
        shapeTask = Task {
            let startTime = Date()
            while !Task.isCancelled {
                let t = min(1, Date().timeIntervalSince(startTime) / duration)
                let eased = Float(t * t * (3 - 2 * t)) //smoothstep
                var frame: [Int: SIMD3<Float>] = [:]
                for (id, end) in targets {
                    guard let start = starts[id] else { continue }
                    frame[id] = start + (end - start) * eased
                }
                updateAtomPositions(frame)
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    // MARK: - starting / opening a molecule

    //fresh empty builder
    func startNew() {
        atoms = []
        bonds = []
        notes = []
        moleculeName = ""
        savedMoleculeID = nil
        savedAtomDBIDs = []
        savedBondDBIDs = []
        selectedAtomIDsForBonding = []
        selectedBondType = nil
        isDeleteMode = false
        chargeTool = nil
        ionicTransfers = [:]
        ionFormationPopup = nil
        isMetallicMode = false
        metallicElement = nil
        savedMetal = nil
        showNotesPanel = false
        showDiagramPanel = false
        panelOffsets = [:]
        nextAtomID = 1
        nextBondID = 1
        moleculeChanged()
        #if os(visionOS)
        statusMessage = "Tap an element to add it, then grab it to move it"
        #else
        statusMessage = "Drag an element into the space to start"
        #endif
    }

    //open a saved molecule from the home page
    func open(_ molecule: Molecule) async {
        startNew()
        moleculeName = molecule.name
        isLoading = true
        statusMessage = "Loading \(molecule.name)..."
        do {
            let loaded = try await MoleculeService.loadMolecule(id: molecule.idMolecule)
            //the database ids become the app ids, which is fine since they're unique
            atoms = loaded.atoms
            bonds = loaded.bonds
            notes = loaded.notes
            savedMoleculeID = molecule.idMolecule
            savedAtomDBIDs = loaded.atoms.map { $0.idAtom }
            savedBondDBIDs = loaded.bonds.map { $0.idBond }
            //new atoms/bonds need ids that don't clash with the loaded ones
            nextAtomID = (atoms.map { $0.idAtom }.max() ?? 0) + 1
            nextBondID = (bonds.map { $0.idBond }.max() ?? 0) + 1
            statusMessage = "Opened \(molecule.name)"
            //a saved metal: bring its metallic bonding (ions + electron sea) right back up
            if let metal = molecule.metal {
                savedMetal = metal
                metallicElement = metal
            }
        } catch {
            statusMessage = "Couldn't open it: \(error.localizedDescription)"
        }
        isLoading = false
    }

    // MARK: - atoms
    
    //RDKit gives positions in ångströms (O-H ≈ 0.96), the scene is in meters
    #if os(visionOS)
    static let angstromToScene: Float = 0.1   //matches your ~10cm spacing in the room (the 3D view uses it for diagrams too)
    #else
    static let angstromToScene: Float = 0.06  //matches the phone spacing
    #endif

    //snap atoms into the real geometry, keeping the molecule roughly where the user built it
    private func applyGeometry(_ positions: [AtomPosition]) {
        updateAtomPositions(geometryTargets(positions))
    }

    //where each atom goes for a backend shape: scaled into the scene and centered where the molecule is now
    private func geometryTargets(_ positions: [AtomPosition]) -> [Int: SIMD3<Float>] {
        guard !atoms.isEmpty else { return [:] }
        let center = atoms.reduce(SIMD3<Float>(0, 0, 0)) {
            $0 + SIMD3($1.xcoord, $1.ycoord, $1.zcoord)
        } / Float(atoms.count)

        var newPositions: [Int: SIMD3<Float>] = [:]
        for p in positions {
            newPositions[p.atomId] = center + SIMD3(p.x, p.y, p.z) * Self.angstromToScene
        }
        return newPositions
    }

    func addAtom(element: String, at position: (x: Float, y: Float, z: Float)) {
        let newAtom = Atom(
            idAtom: nextAtomID, //temporary until i connect to backend
            idMolecule: nil, //temp until i connect to backend
            name: element,
            xcoord: position.x,
            ycoord: position.y,
            zcoord: position.z
        )
        atoms.append(newAtom)
        nextAtomID += 1
        moleculeChanged()
        statusMessage = "Added \(element). Grab it to move it wherever you want."
    }

    //backup for when drag-and-drop isn't working: tap an element to add it near the middle
    //each new one is nudged over a bit so they don't land exactly on top of each other
    func addAtomNearCenter(element: String) {
        #if os(visionOS)
        let spacing: Float = 0.1   //10cm apart in the room
        #else
        let spacing: Float = 0.06  //closer together so they fit on a phone screen
        #endif
        let nudge = Float(atoms.count % 5 - 2) * spacing
        addAtom(element: element, at: (nudge, 0, 0))
    }

    //moving an atom doesn't change the chemistry, so it doesn't reset validation
    func updateAtomPosition(atomID: Int, to position: (x: Float, y: Float, z: Float)) {
        guard let index = atoms.firstIndex(where: { $0.idAtom == atomID }) else { return }
        atoms[index] = atoms[index].moved(to: position.x, position.y, position.z) //(keeps its charge)
    }

    //used after a drag: saves the new spot for every atom that moved
    func updateAtomPositions(_ positions: [Int: SIMD3<Float>]) {
        for (atomID, position) in positions {
            updateAtomPosition(atomID: atomID, to: (position.x, position.y, position.z))
        }
    }

    //every atom connected to this one through bonds (including itself) = its molecule
    func connectedAtomIDs(startingAt atomID: Int) -> Set<Int> {
        var visited: Set<Int> = [atomID]
        var toVisit = [atomID]
        while let current = toVisit.popLast() {
            for bond in bonds {
                let neighbor: Int?
                if bond.idAtom1 == current { neighbor = bond.idAtom2 }
                else if bond.idAtom2 == current { neighbor = bond.idAtom1 }
                else { neighbor = nil }
                if let neighbor, !visited.contains(neighbor) {
                    visited.insert(neighbor)
                    toVisit.append(neighbor)
                }
            }
        }
        return visited
    }

    // MARK: - bonds

    //tapping the same bond type again turns bond mode off
    func toggleBondType(_ type: BondType) {
        if selectedBondType == type {
            selectedBondType = nil
            statusMessage = "Bond mode off"
        } else {
            selectedBondType = type
            isDeleteMode = false //can't be bonding and deleting at the same time
            chargeTool = nil
            isMetallicMode = false
            statusMessage = type == .ionic
                ? "Ionic bond: tap a metal (or + ion) and a nonmetal (or - ion)"
                : "\(type.rawValue.capitalized) bond: tap two atoms to connect them"
        }
        selectedAtomIDsForBonding = []
    }

    // MARK: - tapping (the views call these so delete mode and bond mode live in one place)

    func tapAtom(_ atomID: Int) {
        guard !isShowingDiagram else { return } //no editing while it's a diagram
        if isDeleteMode {
            deleteAtom(atomID)
        } else if isMetallicMode {
            showMetallicBonding(forAtom: atomID)
        } else if let chargeTool {
            changeCharge(of: atomID, by: chargeTool)
        } else {
            selectAtomForBonding(atomID)
        }
    }

    //tapping a bond only does something in delete mode
    func tapBond(_ bondID: Int) {
        guard !isShowingDiagram else { return }
        if isDeleteMode {
            deleteBond(bondID)
        }
    }

    // MARK: - deleting

    func toggleDeleteMode() {
        isDeleteMode.toggle()
        if isDeleteMode {
            selectedBondType = nil //turn bond mode off so taps don't get confused
            chargeTool = nil
            isMetallicMode = false
            selectedAtomIDsForBonding = []
            statusMessage = "Delete mode: tap an atom or bond to remove it"
        } else {
            statusMessage = "Delete mode off"
        }
    }

    //deleting an atom also deletes every bond attached to it (a bond can't point at nothing)
    func deleteAtom(_ atomID: Int) {
        guard let atom = atoms.first(where: { $0.idAtom == atomID }) else { return }
        let attachedBonds = bonds.filter { $0.idAtom1 == atomID || $0.idAtom2 == atomID }
        let attached = attachedBonds.count
        for bond in attachedBonds { undoIonicTransfer(of: bond.idBond) } //its partner ion goes back to neutral
        bonds.removeAll { $0.idAtom1 == atomID || $0.idAtom2 == atomID }
        atoms.removeAll { $0.idAtom == atomID }
        selectedAtomIDsForBonding.removeAll { $0 == atomID }
        moleculeChanged()
        switch attached {
        case 0: statusMessage = "Deleted \(atom.name)"
        case 1: statusMessage = "Deleted \(atom.name) and its bond"
        default: statusMessage = "Deleted \(atom.name) and its \(attached) bonds"
        }
    }

    func deleteBond(_ bondID: Int) {
        guard let bond = bonds.first(where: { $0.idBond == bondID }) else { return }
        let undid = undoIonicTransfer(of: bondID)
        bonds.removeAll { $0.idBond == bondID }
        moleculeChanged()
        statusMessage = undid
            ? "Deleted the ionic bond, and the electrons went back"
            : "Deleted a \(bond.bondType.rawValue) bond"
    }

    func selectAtomForBonding(_ atomID: Int) {
        guard selectedBondType != nil else {
            statusMessage = "Pick a bond type on the right first"
            return
        }

        //tapping an atom you already picked unpicks it
        if let index = selectedAtomIDsForBonding.firstIndex(of: atomID) {
            selectedAtomIDsForBonding.remove(at: index)
            return
        }
        selectedAtomIDsForBonding.append(atomID)

        if selectedAtomIDsForBonding.count == 2 {
            createBond()
        } else {
            statusMessage = "Now tap a second atom"
        }
    }

    private func createBond() {
        guard let bondType = selectedBondType,
              selectedAtomIDsForBonding.count == 2 else {
            return
        }
        let first = selectedAtomIDsForBonding[0]
        let second = selectedAtomIDsForBonding[1]
        selectedAtomIDsForBonding = []

        //don't allow two bonds between the same pair of atoms
        let alreadyBonded = bonds.contains {
            ($0.idAtom1 == first && $0.idAtom2 == second) ||
            ($0.idAtom1 == second && $0.idAtom2 == first)
        }
        if alreadyBonded {
            statusMessage = "Those two atoms are already bonded"
            return
        }

        //two metals don't share or hand over electrons with each other: they pool them into an
        //electron sea. so instead of making a bond, show what metallic bonding looks like
        if let a = atoms.first(where: { $0.idAtom == first }), let b = atoms.first(where: { $0.idAtom == second }),
           Elements.isMetal(a.name), Elements.isMetal(b.name) {
            metallicElement = a.name
            statusMessage = a.name == b.name
                ? "Metal atoms pool their electrons into a shared sea instead of making bonds between two atoms. Here's metallic bonding in \(a.name)"
                : "\(a.name) and \(b.name) together make an alloy, held by metallic bonding. Here's metallic bonding in \(a.name)"
            return
        }

        //covalent bond between a metal and a nonmetal: is it really ionic? (electronegativity difference)
        var partlyIonicHint: String? = nil
        if bondType != .ionic {
            switch covalentCheck(first, second) {
            case .failure(let reason):
                statusMessage = reason.message
                return
            case .success(let hint):
                partlyIonicHint = hint
            }
        }

        //ionic: only sensible pairs, and making it moves the electrons (Na + Cl -> Na+ and Cl-)
        var plan: IonicPlan? = nil
        if bondType == .ionic {
            switch ionicPlan(first, second) {
            case .failure(let reason):
                statusMessage = reason.message
                return
            case .success(let ok):
                plan = ok
                apply(ok)
            }
        }

        let newBond = Bond(idBond: nextBondID, //temporary
                           idMolecule: nil, //temporary until this bonds molecule is saved
                           idAtom1: first,
                           idAtom2: second,
                           bondType: bondType
        )
        bonds.append(newBond)
        if let plan { ionicTransfers[newBond.idBond] = plan }
        nextBondID += 1 //temporary until connect to backend
        moleculeChanged()
        if let plan {
            statusMessage = describe(plan)
            showIonFormation(for: plan)
        } else if let partlyIonicHint {
            statusMessage = partlyIonicHint
        } else {
            statusMessage = "Added a \(bondType.rawValue) bond"
        }
    }

    // MARK: - metallic bonding

    //the Metallic button: tap again to turn it off. like the bond buttons, it changes what tapping an atom does
    func toggleMetallicMode() {
        isMetallicMode.toggle()
        if isMetallicMode {
            selectedBondType = nil
            isDeleteMode = false
            chargeTool = nil
            selectedAtomIDsForBonding = []
            statusMessage = "Metallic bonding: tap a metal atom (like Na, Fe or Cu)"
        } else {
            statusMessage = "Metallic mode off"
        }
    }

    func showMetallicBonding(forAtom atomID: Int) {
        guard let atom = atoms.first(where: { $0.idAtom == atomID }) else { return }
        guard Elements.isMetal(atom.name) else {
            statusMessage = "\(atom.name) isn't a metal, so it doesn't do metallic bonding. Tap a metal atom"
            return
        }
        metallicElement = atom.name
        statusMessage = "Metallic bonding in \(atom.name)"
    }

    func closeMetallicBonding() {
        metallicElement = nil
    }

    //saves a metal to "my molecules" as its own entry, like "Sodium (metal)": one atom of it, plus the
    //metal column set, so opening it from Home brings the lattice back. metals skip Validate
    //(there's no molecule for RDKit to check), so this doesn't need a passing validation
    func saveMetal(_ symbol: String) {
        guard !isSavingMetal else { return }
        let name = "\(Elements.info(for: symbol)?.name ?? symbol) (metal)"
        isSavingMetal = true
        Task {
            do {
                _ = try await MoleculeService.save(
                    existingMoleculeID: nil, //always its own new entry, separate from whatever you're building
                    name: name,
                    userID: currentUserID,
                    atoms: [Atom(idAtom: 1, idMolecule: nil, name: symbol, xcoord: 0, ycoord: 0, zcoord: 0)],
                    bonds: [],
                    oldAtomDBIDs: [],
                    oldBondDBIDs: [],
                    pendingNotes: [],
                    metal: symbol
                )
                savedMetal = symbol
                statusMessage = "Saved \"\(name)\" to your molecules"
            } catch {
                statusMessage = "Couldn't save the metal: \(error.localizedDescription)"
            }
            isSavingMetal = false
        }
    }

    // MARK: - charges + ionic bonds

    //the + / - tools: tap again to turn off. like delete mode, it changes what tapping an atom does
    func toggleChargeTool(_ change: Int) {
        if chargeTool == change {
            chargeTool = nil
            statusMessage = "Charge tool off"
        } else {
            chargeTool = change
            selectedBondType = nil
            isDeleteMode = false
            isMetallicMode = false
            selectedAtomIDsForBonding = []
            statusMessage = change > 0 ? "Tap an atom to add + charge" : "Tap an atom to add - charge"
        }
    }

    func changeCharge(of atomID: Int, by change: Int) {
        guard let index = atoms.firstIndex(where: { $0.idAtom == atomID }) else { return }
        let newCharge = atoms[index].charge + change
        guard abs(newCharge) <= 4 else {
            statusMessage = "That's as far as charges go here"
            return
        }
        atoms[index] = atoms[index].withCharge(newCharge)
        moleculeChanged()
        let atom = atoms[index]
        statusMessage = newCharge == 0 ? "\(atom.name) is neutral again" : "\(atom.name) is now \(Elements.label(for: atom))"
    }

    //what an ionic bond does to the two atoms' charges
    struct IonicPlan {
        let cationID: Int   //the + side
        let anionID: Int    //the - side
        let cationChange: Int
        let anionChange: Int
    }

    struct IonicRefusal: Error {
        let message: String
    }

    //how many more electrons an atom wants for a full outer shell (8, or 2 for H).
    //each covalent bond counts as one shared electron, and a - charge means it already took some
    private func electronsWanted(by atom: Atom) -> Int {
        guard let valence = Elements.info(for: atom.name)?.valenceElectrons else { return 0 }
        let target = atom.name == "H" ? 2 : 8
        let shared = bonds
            .filter { ($0.idAtom1 == atom.idAtom || $0.idAtom2 == atom.idAtom) && $0.bondType != .ionic }
            .reduce(0) { $0 + ElectronLayout.bondOrder($1.bondType) }
        return max(0, target - (valence - atom.charge + shared))
    }

    //the rules for a sensible ionic bond between two atoms (in either order):
    //  - a + ion and a - ion: fine, nothing moves
    //  - a metal and a nonmetal that wants electrons: the metal hands its outer electrons over
    //    (as many as the metal usually gives and the nonmetal can take)
    //  - a metal and a - ion (like the O- in acetate): the metal gives one to balance it
    //  - a + ion (like NH4+) and a nonmetal: the nonmetal becomes the - ion
    //  anything else (two metals, two nonmetals, noble gases...) isn't ionic, and the message says why
    func ionicPlan(_ firstID: Int, _ secondID: Int) -> Result<IonicPlan, IonicRefusal> {
        guard let a = atoms.first(where: { $0.idAtom == firstID }),
              let b = atoms.first(where: { $0.idAtom == secondID }) else {
            return .failure(IonicRefusal(message: "Couldn't find those atoms"))
        }
        let pairs = [(a, b), (b, a)]

        //already a + ion and a - ion
        for (plus, minus) in pairs where plus.charge > 0 && minus.charge < 0 {
            return .success(IonicPlan(cationID: plus.idAtom, anionID: minus.idAtom, cationChange: 0, anionChange: 0))
        }

        for (metal, other) in pairs where Elements.isMetal(metal.name) {
            let canGive = Elements.usualCationCharge(metal.name) - max(metal.charge, 0)
            if other.charge < 0 {
                //the other one is already a - ion: the metal gives enough to balance it
                guard canGive > 0 else {
                    return .failure(IonicRefusal(message: "\(Elements.label(for: metal)) already gave away its outer electrons"))
                }
                let moved = min(canGive, -other.charge)
                return .success(IonicPlan(cationID: metal.idAtom, anionID: other.idAtom, cationChange: moved, anionChange: 0))
            }
            if Elements.anionFormers.contains(other.name) {
                let wants = electronsWanted(by: other)
                guard canGive > 0 else {
                    return .failure(IonicRefusal(message: "\(Elements.label(for: metal)) already gave away its outer electrons"))
                }
                guard wants > 0 else {
                    return .failure(IonicRefusal(message: "\(Elements.label(for: other)) already has a full outer shell, so it can't take more electrons"))
                }
                let moved = min(canGive, wants)
                return .success(IonicPlan(cationID: metal.idAtom, anionID: other.idAtom, cationChange: moved, anionChange: -moved))
            }
        }

        //a + ion that isn't a metal (like N in NH4+) with a nonmetal: the nonmetal becomes the - ion
        for (plus, other) in pairs where plus.charge > 0 && Elements.anionFormers.contains(other.name) && other.charge == 0 {
            let wants = electronsWanted(by: other)
            guard wants > 0 else {
                return .failure(IonicRefusal(message: "\(other.name) already has a full outer shell, so it can't become a - ion"))
            }
            return .success(IonicPlan(cationID: plus.idAtom, anionID: other.idAtom, cationChange: 0, anionChange: -min(plus.charge, wants)))
        }

        //not ionic: say why, so it teaches something
        let nobleGases: Set<String> = ["He", "Ne", "Ar", "Kr", "Xe", "Rn"]
        if let noble = [a, b].first(where: { nobleGases.contains($0.name) }) {
            return .failure(IonicRefusal(message: "\(noble.name) is a noble gas: its shell is already full, so it doesn't form ions"))
        }
        if Elements.isMetal(a.name) && Elements.isMetal(b.name) {
            return .failure(IonicRefusal(message: "Two metals don't form an ionic bond (metals hold together with metallic bonding)"))
        }
        if !Elements.isMetal(a.name) && !Elements.isMetal(b.name) {
            return .failure(IonicRefusal(message: "\(a.name) and \(b.name) would share electrons (covalent), not hand them over. Ionic bonds are between a metal and a nonmetal, or a + ion and a - ion"))
        }
        return .failure(IonicRefusal(message: "Those two don't make an ionic bond"))
    }

    //the textbook rule for a metal bonded to a nonmetal, by electronegativity difference (ΔEN):
    //  2.0 or more (Na-Cl 2.2, Mg-O 2.1): electrons get handed over, not shared -> refuse, use Ionic instead
    //  1.5 to 2.0 (Al-Cl 1.6): really in between -> allowed, with a hint that it's partly ionic
    //  less: a normal covalent bond, nothing to say
    //(only for metal + nonmetal: H-F is 1.8 but it's a polar covalent bond, not ionic)
    //success gives back an optional hint for the status line
    func covalentCheck(_ firstID: Int, _ secondID: Int) -> Result<String?, IonicRefusal> {
        guard let a = atoms.first(where: { $0.idAtom == firstID }),
              let b = atoms.first(where: { $0.idAtom == secondID }),
              Elements.isMetal(a.name) != Elements.isMetal(b.name),
              let difference = Elements.electronegativityDifference(a.name, b.name) else {
            return .success(nil)
        }
        let shown = String(format: "%.1f", difference)
        if difference >= 2.0 {
            return .failure(IonicRefusal(message:
                "\(a.name) and \(b.name) don't share electrons: their electronegativity difference is \(shown), so this bond is ionic. Use the Ionic bond"))
        }
        if difference >= 1.5 {
            return .success("Added a bond. It's partly ionic: \(a.name) and \(b.name) have an electronegativity difference of \(shown)")
        }
        return .success(nil)
    }

    // MARK: - electron transfer animation

    var hasIonicBonds: Bool {
        bonds.contains { $0.bondType == .ionic }
    }

    //pops up the animation for the bond that was just made (only if electrons actually moved)
    private func showIonFormation(for plan: IonicPlan) {
        let moved = plan.cationChange
        guard moved > 0,
              let cation = atoms.first(where: { $0.idAtom == plan.cationID }),
              let anion = atoms.first(where: { $0.idAtom == plan.anionID }) else { return }
        //just these two atoms, with their charges from only this bond (so Ca's 2nd Cl shows Ca+ -> Ca2+)
        ionFormationPopup = IonFormation(
            atoms: [cation, anion],
            bonds: bonds,
            transfers: [IonTransfer(cationID: cation.idAtom, anionID: anion.idAtom, electrons: moved)]
        )
    }

    func dismissIonFormationPopup() {
        ionFormationPopup = nil
    }

    //the whole compound for the Diagram tab's "Ions" replay: works out which metal gave how many
    //electrons to which partner, from the charges. each metal hands out its + charge's worth of
    //electrons to the - ions it's bonded to, until each one is full (Ca2+ gives 1 to each Cl-)
    func ionFormation() -> IonFormation? {
        let ionic = bonds.filter { $0.bondType == .ionic }
        guard !ionic.isEmpty else { return nil }
        let charge = Dictionary(uniqueKeysWithValues: atoms.map { ($0.idAtom, $0.charge) })
        let name = Dictionary(uniqueKeysWithValues: atoms.map { ($0.idAtom, $0.name) })

        var canGive: [Int: Int] = [:]   //electrons each metal still has to hand out
        var canTake: [Int: Int] = [:]   //electrons each - ion still has room for
        for (id, q) in charge {
            if q > 0, Elements.isMetal(name[id] ?? "") { canGive[id] = q }
            if q < 0 { canTake[id] = -q }
        }

        var transfers: [IonTransfer] = []
        for bond in ionic {
            let first = charge[bond.idAtom1] ?? 0
            let (cationID, anionID) = first > 0 ? (bond.idAtom1, bond.idAtom2) : (bond.idAtom2, bond.idAtom1)
            let moved = min(canGive[cationID] ?? 0, canTake[anionID] ?? 0)
            canGive[cationID, default: 0] -= moved
            canTake[anionID, default: 0] -= moved
            transfers.append(IonTransfer(cationID: cationID, anionID: anionID, electrons: moved))
        }
        let involved = Set(transfers.flatMap { [$0.cationID, $0.anionID] })
        return IonFormation(atoms: atoms.filter { involved.contains($0.idAtom) }, bonds: bonds, transfers: transfers)
    }

    private func apply(_ plan: IonicPlan, undo: Bool = false) {
        let sign = undo ? -1 : 1
        for (id, change) in [(plan.cationID, plan.cationChange), (plan.anionID, plan.anionChange)] where change != 0 {
            if let index = atoms.firstIndex(where: { $0.idAtom == id }) {
                atoms[index] = atoms[index].withCharge(atoms[index].charge + sign * change)
            }
        }
    }

    //puts the electrons back when an ionic bond made this session is deleted. returns true if it did
    @discardableResult
    private func undoIonicTransfer(of bondID: Int) -> Bool {
        guard let plan = ionicTransfers.removeValue(forKey: bondID) else { return false }
        apply(plan, undo: true)
        return true
    }

    //"Na gave 1 electron to Cl: now Na⁺ and Cl⁻"
    private func describe(_ plan: IonicPlan) -> String {
        guard let cation = atoms.first(where: { $0.idAtom == plan.cationID }),
              let anion = atoms.first(where: { $0.idAtom == plan.anionID }) else { return "Added an ionic bond" }
        let moved = max(plan.cationChange, -plan.anionChange)
        let ions = "\(Elements.label(for: cation)) and \(Elements.label(for: anion))"
        if plan.cationChange > 0 && plan.anionChange < 0 {
            return "\(cation.name) gave \(moved) electron\(moved == 1 ? "" : "s") to \(anion.name): now \(ions)"
        }
        return "Ionic bond between \(ions)"
    }

    // MARK: - validate + save

    //any change to atoms or bonds means you have to validate again before saving
    private func moleculeChanged() {
        validationState = .notChecked
        problemAtomIDs = []
        validationRun += 1
        resetDiagram() //the old diagram is for the old molecule
    }

    func validate() {
        if atoms.isEmpty {
            validationState = .invalid("Add at least one atom first")
            statusMessage = "Add at least one atom first"
            return
        }

        isValidating = true
        statusMessage = "Checking your molecule..."
        let run = validationRun
        let atomsToCheck = atoms
        let bondsToCheck = bonds

        Task {
            do {
                let result = try await MoleculeService.validate(atoms: atomsToCheck, bonds: bondsToCheck)
                //if they edited while it was checking, this result is for an old molecule so ignore it
                guard run == validationRun else { isValidating = false; return }

                if result.valid {
                    diagramLayouts = result.diagram
                    validationState = .valid
                    conformers = result.conformers ?? []
                    selectedConformer = 0
                    if let positions = result.positions {
                        withAnimation { applyGeometry(positions) }
                        statusMessage = hasMultipleShapes
                            ? "Looks good! It can take \(conformers.count) shapes; this is the most stable one. See Shapes in the sidebar. You can save now."
                            : "Looks good! Snapped to the real shape. You can save now."
                    } else {
                        //the bond counts work, but RDKit couldn't find a real 3D shape
                        //(e.g. a ring of all double bonds: C=C=C wants to be straight, a ring forces it to bend)
                        statusMessage = "The bonds add up, but this molecule is too strained to exist in 3D, so it stayed as you drew it. You can still save it."
                    }
                } else {
                    problemAtomIDs = Set(result.errors.compactMap { $0.atomId })
                    let first = result.errors.first?.message ?? "Something's off with this molecule"
                    let extra = result.errors.count > 1 ? " (+\(result.errors.count - 1) more)" : ""
                    validationState = .invalid(first)
                    statusMessage = first + extra
                }
            } catch {
                validationState = .invalid("Couldn't validate")
                statusMessage = "Couldn't validate: \(error.localizedDescription)"
            }
            isValidating = false
        }
    }
    // MARK: - add missing hydrogens

    //the backend (RDKit) works out how many H's each atom is missing, then we add them,
    //bond each one to its atom, and validate again, which also snaps everything into the real shape
    func addMissingHydrogens() {
        guard !atoms.isEmpty, !isAddingHydrogens else { return }
        isAddingHydrogens = true
        statusMessage = "Figuring out which hydrogens are missing..."
        let run = validationRun
        let atomsToCheck = atoms
        let bondsToCheck = bonds

        Task {
            do {
                let result = try await MoleculeService.missingHydrogens(atoms: atomsToCheck, bonds: bondsToCheck)
                //if they edited while it was thinking, the answer is for an old molecule, so ignore it
                guard run == validationRun else { isAddingHydrogens = false; return }

                var added = 0
                for missing in result.hydrogens {
                    added += addHydrogens(missing.count, to: missing.atomId)
                }
                if added > 0 {
                    moleculeChanged()
                }

                if !result.errors.isEmpty {
                    //some problems can't be fixed with hydrogens (like too many bonds), so point those out
                    problemAtomIDs = Set(result.errors.compactMap { $0.atomId })
                    let first = result.errors.first?.message ?? "Something's off with this molecule"
                    validationState = .invalid(first)
                    statusMessage = added > 0 ? "Added \(added) hydrogen\(added == 1 ? "" : "s"), but: \(first)" : first
                } else if added > 0 {
                    statusMessage = "Added \(added) hydrogen\(added == 1 ? "" : "s"). Checking it again..."
                    isAddingHydrogens = false
                    validate() //should pass now, and snaps the new H's into the right spots
                    return
                } else if case .invalid = validationState {
                    statusMessage = "No hydrogens are missing, so the problem is something else"
                } else {
                    statusMessage = "No hydrogens are missing. Tap Validate to check the rest."
                }
            } catch {
                statusMessage = "Couldn't add hydrogens: \(error.localizedDescription)"
            }
            isAddingHydrogens = false
        }
    }

    //adds `count` H's around one atom, each bonded to it, pointing away from its other bonds
    //(only roughly placed: validating right after moves them to the real geometry)
    //returns how many it added
    private func addHydrogens(_ count: Int, to atomID: Int) -> Int {
        guard count > 0, let parent = atoms.first(where: { $0.idAtom == atomID }) else { return 0 }
        let center = SIMD3(parent.xcoord, parent.ycoord, parent.zcoord)
        let bondLength = 1.1 * Self.angstromToScene //about a real C-H bond, in scene units

        //the direction pointing away from the atoms it's already bonded to
        var away = SIMD3<Float>(0, 0, 0)
        var hasNeighbors = false
        for bond in bonds where bond.idAtom1 == atomID || bond.idAtom2 == atomID {
            let otherID = bond.idAtom1 == atomID ? bond.idAtom2 : bond.idAtom1
            guard let other = atoms.first(where: { $0.idAtom == otherID }) else { continue }
            let toCenter = center - SIMD3(other.xcoord, other.ycoord, other.zcoord)
            if simd_length(toCenter) > 0.0001 { away += simd_normalize(toCenter) }
            hasNeighbors = true
        }
        let baseAngle = simd_length(away) > 0.0001 ? atan2(away.y, away.x) : Float.pi / 2

        for k in 0..<count {
            //no bonds yet: spread evenly all the way around. otherwise: fan out on the open side
            let angle: Float
            if hasNeighbors {
                let step = min(60, 240 / Float(count)) * .pi / 180
                angle = baseAngle + (Float(k) - Float(count - 1) / 2) * step
            } else {
                angle = baseAngle + Float(k) * 2 * .pi / Float(count)
            }
            let spot = center + bondLength * SIMD3(cos(angle), sin(angle), 0)
            atoms.append(Atom(idAtom: nextAtomID, idMolecule: nil, name: "H",
                              xcoord: spot.x, ycoord: spot.y, zcoord: spot.z))
            bonds.append(Bond(idBond: nextBondID, idMolecule: nil,
                              idAtom1: atomID, idAtom2: nextAtomID, bondType: .single))
            nextAtomID += 1
            nextBondID += 1
        }
        return count
    }

    func save() {
        guard canSave else { return }
        let name = moleculeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            statusMessage = "Give your molecule a name first"
            return
        }

        isSaving = true
        statusMessage = "Saving..."
        // copies, so editing while it saves doesn't mix things up
        let atomsToSave = atoms
        let bondsToSave = bonds
        let pendingNotes = notes.filter { $0.idMoleculeNotes == nil }
        let isUpdate = savedMoleculeID != nil

        Task {
            do {
                let result = try await MoleculeService.save(
                    existingMoleculeID: savedMoleculeID,
                    name: name,
                    userID: currentUserID,
                    atoms: atomsToSave,
                    bonds: bondsToSave,
                    oldAtomDBIDs: savedAtomDBIDs,
                    oldBondDBIDs: savedBondDBIDs,
                    pendingNotes: pendingNotes
                )
                savedMoleculeID = result.moleculeID
                savedAtomDBIDs = result.atomDBIDs
                savedBondDBIDs = result.bondDBIDs
                // swap the waiting notes for their saved versions
                notes = notes.filter { $0.idMoleculeNotes != nil } + result.savedNotes
                statusMessage = isUpdate
                    ? "Updated \"\(name)\""
                    : "Saved \"\(name)\" to the database (molecule #\(result.moleculeID))"
            } catch {
                statusMessage = "Save failed: \(error.localizedDescription)"
            }
            isSaving = false
        }
    }

    // MARK: - notes

    //if the molecule is already saved, the note goes straight to the database and if not it waits and gets saved together with the molecule
    func addNote(name: String, text: String) async {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteText: String? = trimmedText.isEmpty ? nil : trimmedText

        guard let moleculeID = savedMoleculeID else {
            notes.append(MolNote(idMoleculeNotes: nil, name: name, note: noteText, idMolecule: nil))
            statusMessage = "Note added. It'll be saved when you save the molecule."
            return
        }
        do {
            let saved = try await MoleculeService.addNote(name: name, text: noteText, moleculeID: moleculeID)
            notes.append(saved)
            statusMessage = "Note saved"
        } catch {
            statusMessage = "Couldn't save the note: \(error.localizedDescription)"
        }
    }

    //change a note's title/text. notes that are already in the database get updated there too;
    //notes waiting for the first save just change here (they get saved with the molecule)
    //returns false if it couldn't save, so the editor can stay open
    @discardableResult
    func updateNote(_ note: MolNote, name: String, text: String) async -> Bool {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteText: String? = trimmedText.isEmpty ? nil : trimmedText
        if let noteID = note.idMoleculeNotes {
            do {
                try await MoleculeService.updateNote(id: noteID, name: name, text: noteText)
            } catch {
                statusMessage = "Couldn't update the note: \(error.localizedDescription)"
                return false
            }
        }
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            notes[index].name = name
            notes[index].note = noteText
        }
        statusMessage = "Note updated"
        return true
    }

    @discardableResult
    func deleteNote(_ note: MolNote) async -> Bool {
        if let noteID = note.idMoleculeNotes {
            do {
                try await MoleculeService.deleteNote(id: noteID)
            } catch {
                statusMessage = "Couldn't delete the note: \(error.localizedDescription)"
                return false
            }
        }
        notes.removeAll { $0.id == note.id }
        statusMessage = "Note deleted"
        return true
    }

    func clear() {
        atoms = []
        bonds = []
        selectedAtomIDsForBonding = []
        isDeleteMode = false
        chargeTool = nil
        ionicTransfers = [:]
        ionFormationPopup = nil
        isMetallicMode = false
        metallicElement = nil
        savedMetal = nil
        moleculeChanged()
        statusMessage = "Cleared. Add an element to start again"
    }
}
