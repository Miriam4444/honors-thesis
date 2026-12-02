//
//  IonFormationView.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 12/2/26.
//
//the electron-transfer animation for ionic bonds:
//  1. the atoms start neutral, with their outer electrons drawn as Lewis dots
//  2. the metal's outer electron(s) fly over to the nonmetal
//  3. the charges flip as each electron leaves / lands (Na -> Na+, Cl -> Cl-)
//  4. the + ion shrinks and the - ion grows (it lost / gained an electron shell's worth of room)
//  5. brackets show up around each ion, like a textbook Lewis structure: [Na]+ [:Cl:]-
//
//used two ways: a quick pop-up right after you make an ionic bond, and the "Ions" tab in
//Diagram, where you can replay it for the whole compound.

import SwiftUI

//one ionic bond's worth of electrons moving from a + ion to a - ion
struct IonTransfer {
    let cationID: Int
    let anionID: Int
    let electrons: Int //0 if they were already ions (like NH4+ and Cl-): they just attract
}

//everything the animation needs: the atoms (in their final, charged state), the bonds, and who gave what to whom
struct IonFormation: Identifiable {
    let id = UUID()
    let createdAt = Date() //the pop-up plays from this moment (so redrawing the screen doesn't restart it)
    let atoms: [Atom]
    let bonds: [Bond]
    let transfers: [IonTransfer]
}

struct IonFormationView: View {
    let formation: IonFormation
    let start: Date //when it started playing (change it to replay)
    var showsCaption = true

    //timing, in seconds
    private let pause = 0.6        //look at the neutral atoms first
    private let flight = 1.0       //how long one electron takes to fly over
    private let stagger = 0.25     //the second electron of Mg -> O leaves a bit after the first
    private let settle = 0.5       //shrink / grow
    private var end: Double {
        let most = formation.transfers.map(\.electrons).max() ?? 0
        return pause + Double(max(most - 1, 0)) * stagger + flight + settle
    }

    var body: some View {
        VStack(spacing: 6) {
            TimelineView(.animation) { timeline in
                let elapsed = timeline.date.timeIntervalSince(start)
                Canvas { context, size in
                    draw(at: elapsed, in: &context, size: size)
                }
            }
            if showsCaption {
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - what to say

    private var caption: String {
        let lines = formation.transfers.map { transfer -> String in
            guard let cation = atom(transfer.cationID), let anion = atom(transfer.anionID) else { return "" }
            if transfer.electrons == 0 {
                return "\(Elements.label(for: cation)) and \(Elements.label(for: anion)) were already ions, so they just attract"
            }
            let s = transfer.electrons == 1 ? "" : "s"
            return "\(cation.name) gives \(transfer.electrons) electron\(s) to \(anion.name)"
        }
        let ions = formation.atoms
            .filter { atom in formation.transfers.contains { $0.cationID == atom.idAtom || $0.anionID == atom.idAtom } }
            .map { Elements.label(for: $0) }
        var unique: [String] = []
        for ion in ions where !unique.contains(ion) { unique.append(ion) }
        return lines.joined(separator: "\n") + "\nNow they're " + unique.joined(separator: " and ") + " ions, held together by their opposite charges"
    }

    // MARK: - drawing

    private func atom(_ id: Int) -> Atom? {
        formation.atoms.first { $0.idAtom == id }
    }

    //one electron's trip: when it leaves and when it lands
    private func flightTimes(electron index: Int) -> (leave: Double, land: Double) {
        let leave = pause + Double(index) * stagger
        return (leave, leave + flight)
    }

    //how many electrons have left (cation) / landed (anion) by time t, per atom
    private func movedSoFar(at t: Double) -> (given: [Int: Int], received: [Int: Int]) {
        var given: [Int: Int] = [:], received: [Int: Int] = [:]
        for transfer in formation.transfers {
            for e in 0..<transfer.electrons {
                let times = flightTimes(electron: e)
                if t >= times.leave { given[transfer.cationID, default: 0] += 1 }
                if t >= times.land { received[transfer.anionID, default: 0] += 1 }
            }
        }
        return (given, received)
    }

    //all the electrons each atom gives / gets by the end
    private var totals: (given: [Int: Int], received: [Int: Int]) {
        movedSoFar(at: .infinity)
    }

    private func draw(at t: Double, in context: inout GraphicsContext, size: CGSize) {
        let spots = layout(in: size)
        guard !spots.isEmpty else { return }
        let baseRadius = min(26, max(14, size.height * 0.13))
        let now = movedSoFar(at: t)
        let total = totals

        //the charge each atom has at time t: final charge, minus whatever hasn't happened yet
        func charge(_ atom: Atom) -> Int {
            let notGivenYet = (total.given[atom.idAtom] ?? 0) - (now.given[atom.idAtom] ?? 0)
            let notReceivedYet = (total.received[atom.idAtom] ?? 0) - (now.received[atom.idAtom] ?? 0)
            return atom.charge - notGivenYet + notReceivedYet
        }

        //shrink/grow once its electrons are all done moving
        let settleProgress = CGFloat(min(1, max(0, (t - (end - settle)) / settle)))
        func radius(_ atom: Atom) -> CGFloat {
            if (total.given[atom.idAtom] ?? 0) > 0 { return baseRadius * (1 - 0.25 * settleProgress) } //+ ion shrinks
            if (total.received[atom.idAtom] ?? 0) > 0 { return baseRadius * (1 + 0.25 * settleProgress) } //- ion grows
            return baseRadius
        }

        //dashed lines between the ions (the attraction)
        for transfer in formation.transfers {
            guard let a = spots[transfer.cationID], let b = spots[transfer.anionID] else { continue }
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            context.stroke(path, with: .color(.gray.opacity(0.35)),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 6]))
        }

        //the atoms, their dots, and their labels
        for atom in formation.atoms {
            guard let center = spots[atom.idAtom] else { continue }
            let r = radius(atom)
            let q = charge(atom)
            let ball = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            context.fill(ball, with: .color(Elements.color(for: atom.name).opacity(0.85)))
            context.stroke(ball, with: .color(.gray.opacity(0.6)), lineWidth: 1)

            //covalent bonds to the rest of a bigger ion (like the C in acetate), as short stubs pointing away
            let partner = partnerDirection(of: atom, spots: spots)
            let covalent = covalentBondCount(of: atom)
            for i in 0..<covalent {
                let angle = atan2(-partner.y, -partner.x) + (CGFloat(i) - CGFloat(covalent - 1) / 2) * 0.6
                var stub = Path()
                stub.move(to: CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r))
                stub.addLine(to: CGPoint(x: center.x + cos(angle) * (r + 14), y: center.y + sin(angle) * (r + 14)))
                context.stroke(stub, with: .color(.gray), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }

            drawDots(for: atom, charge: q, center: center, radius: r, in: &context)

            let label = Text(atom.name + Elements.chargeText(q))
                .font(.system(size: r * 0.7, weight: .semibold))
                .foregroundStyle(Elements.labelColor(for: atom.name))
            context.draw(label, at: center)
        }

        //the electrons in flight
        for transfer in formation.transfers {
            guard let from = spots[transfer.cationID], let to = spots[transfer.anionID] else { continue }
            for e in 0..<transfer.electrons {
                let times = flightTimes(electron: e)
                guard t >= times.leave && t < times.land else { continue }
                let raw = CGFloat((t - times.leave) / flight)
                let p = raw * raw * (3 - 2 * raw) //smoothstep
                //a little arc so it looks like it's jumping across
                let lift = sin(p * .pi) * baseRadius * 0.9
                let point = CGPoint(x: from.x + (to.x - from.x) * p, y: from.y + (to.y - from.y) * p - lift)
                drawElectron(at: point, size: 9, in: &context)
            }
        }

        //brackets at the end, like a textbook: [Na]+ [:Cl:]-
        let bracketFade = min(1, max(0, (t - end) / 0.4))
        if bracketFade > 0 {
            var faded = context
            faded.opacity = bracketFade
            for atom in formation.atoms where atom.charge != 0 && covalentBondCount(of: atom) == 0 {
                guard let center = spots[atom.idAtom] else { continue }
                drawBrackets(around: center, radius: radius(atom) + 12, charge: atom.charge, in: &faded)
            }
        }
    }

    //Lewis dots around an atom: up to 4 sides (top, right, bottom, left), 1 per side first, then pairs.
    //sides used by covalent bonds are skipped
    private func drawDots(for atom: Atom, charge: Int, center: CGPoint, radius r: CGFloat, in context: inout GraphicsContext) {
        guard let valence = Elements.info(for: atom.name)?.valenceElectrons else { return } //transition metals: no dots
        let covalent = covalentBondCount(of: atom)
        let bondOrders = formation.bonds
            .filter { ($0.idAtom1 == atom.idAtom || $0.idAtom2 == atom.idAtom) && $0.bondType != .ionic }
            .reduce(0) { $0 + ElectronLayout.bondOrder($1.bondType) }
        let count = max(0, valence - bondOrders - charge)
        guard count > 0 else { return }

        let sideCount = atom.name == "H" || atom.name == "He" ? 1 : 4
        let usable = max(1, sideCount - covalent)
        //side angles: top, right, bottom, left (screen y points down)
        let sideAngles: [CGFloat] = [-.pi / 2, 0, .pi / 2, .pi]
        var perSide = Array(repeating: 0, count: usable)
        for i in 0..<count { perSide[i % usable] += 1 }

        let distance = r + 7
        for (side, dots) in perSide.enumerated() where dots > 0 {
            let angle = sideAngles[side % sideAngles.count]
            let mid = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
            let along = CGPoint(x: -sin(angle), y: cos(angle)) //sideways, to put a pair side by side
            let offsets: [CGFloat] = dots == 1 ? [0] : [-4, 4]
            for offset in offsets.prefix(dots) {
                drawElectron(at: CGPoint(x: mid.x + along.x * offset, y: mid.y + along.y * offset), size: 5, in: &context)
            }
        }
    }

    //plain dots, the same color as the letters (textbook Lewis style)
    private func drawElectron(at point: CGPoint, size: CGFloat, in context: inout GraphicsContext) {
        let dot = Path(ellipseIn: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
        context.fill(dot, with: .color(.primary))
    }

    private func drawBrackets(around center: CGPoint, radius r: CGFloat, charge: Int, in context: inout GraphicsContext) {
        let lip: CGFloat = 6
        var left = Path()
        left.move(to: CGPoint(x: center.x - r + lip, y: center.y - r))
        left.addLine(to: CGPoint(x: center.x - r, y: center.y - r))
        left.addLine(to: CGPoint(x: center.x - r, y: center.y + r))
        left.addLine(to: CGPoint(x: center.x - r + lip, y: center.y + r))
        var right = Path()
        right.move(to: CGPoint(x: center.x + r - lip, y: center.y - r))
        right.addLine(to: CGPoint(x: center.x + r, y: center.y - r))
        right.addLine(to: CGPoint(x: center.x + r, y: center.y + r))
        right.addLine(to: CGPoint(x: center.x + r - lip, y: center.y + r))
        context.stroke(left, with: .color(.primary.opacity(0.7)), lineWidth: 1.5)
        context.stroke(right, with: .color(.primary.opacity(0.7)), lineWidth: 1.5)
        //the charge goes at the top right, outside the bracket
        let size = abs(charge) == 1 ? "" : "\(abs(charge))"
        context.draw(Text(size + (charge > 0 ? "+" : "−")).font(.caption.bold()),
                     at: CGPoint(x: center.x + r + 8, y: center.y - r + 2))
    }

    private func covalentBondCount(of atom: Atom) -> Int {
        formation.bonds.filter { ($0.idAtom1 == atom.idAtom || $0.idAtom2 == atom.idAtom) && $0.bondType != .ionic }.count
    }

    //which way this atom's ionic partner(s) are, so stubs can point the other way
    private func partnerDirection(of atom: Atom, spots: [Int: CGPoint]) -> CGPoint {
        guard let center = spots[atom.idAtom] else { return CGPoint(x: 1, y: 0) }
        var sum = CGPoint.zero
        for transfer in formation.transfers {
            let otherID: Int
            if transfer.cationID == atom.idAtom { otherID = transfer.anionID }
            else if transfer.anionID == atom.idAtom { otherID = transfer.cationID }
            else { continue }
            if let other = spots[otherID] { sum.x += other.x - center.x; sum.y += other.y - center.y }
        }
        let length = max(0.001, (sum.x * sum.x + sum.y * sum.y).squareRoot())
        return CGPoint(x: sum.x / length, y: sum.y / length)
    }

    // MARK: - where everything goes

    //each group of ions connected by ionic bonds gets its own row: the ion with the most partners
    //goes in the middle and its partners go around it (left, right, above, below...)
    private func layout(in size: CGSize) -> [Int: CGPoint] {
        var neighbors: [Int: [Int]] = [:]
        for transfer in formation.transfers {
            neighbors[transfer.cationID, default: []].append(transfer.anionID)
            neighbors[transfer.anionID, default: []].append(transfer.cationID)
        }
        var unplaced = Set(neighbors.keys)
        var groups: [[Int: CGPoint]] = [] //positions in "units" (1 = the distance between partners)
        let angles: [CGFloat] = [.pi, 0, -.pi / 2, .pi / 2, 3 * .pi / 4, .pi / 4, -3 * .pi / 4, -.pi / 4]

        while let first = unplaced.min() {
            //collect this group
            var group: Set<Int> = []
            var stack = [first]
            while let id = stack.popLast() {
                if group.contains(id) { continue }
                group.insert(id)
                stack.append(contentsOf: neighbors[id] ?? [])
            }
            unplaced.subtract(group)

            let center = group.max { (neighbors[$0]?.count ?? 0, -$0) < (neighbors[$1]?.count ?? 0, -$1) } ?? first
            var spots: [Int: CGPoint] = [center: .zero]
            var queue = [center]
            while !queue.isEmpty {
                let id = queue.removeFirst()
                let here = spots[id] ?? .zero
                var slot = 0
                for other in neighbors[id] ?? [] where spots[other] == nil {
                    //skip directions that are already taken
                    var spot = CGPoint.zero
                    repeat {
                        let angle = angles[slot % angles.count]
                        let reach = CGFloat(1 + slot / angles.count)
                        spot = CGPoint(x: here.x + cos(angle) * reach, y: here.y + sin(angle) * reach)
                        slot += 1
                    } while spots.values.contains(where: { abs($0.x - spot.x) < 0.3 && abs($0.y - spot.y) < 0.3 })
                    spots[other] = spot
                    queue.append(other)
                }
            }
            groups.append(spots)
        }

        //stack the groups top to bottom, then scale everything to fit the space
        var all: [Int: CGPoint] = [:]
        var y: CGFloat = 0
        for group in groups {
            let minY = group.values.map(\.y).min() ?? 0
            let maxY = group.values.map(\.y).max() ?? 0
            for (id, p) in group { all[id] = CGPoint(x: p.x, y: p.y - minY + y) }
            y += (maxY - minY) + 1.2
        }
        guard !all.isEmpty else { return [:] }
        let xs = all.values.map(\.x), ys = all.values.map(\.y)
        let width = max(1, (xs.max()! - xs.min()!)), height = max(1, (ys.max()! - ys.min()!))
        let margin: CGFloat = 60
        let scale = min((size.width - margin * 2) / width, (size.height - margin * 2) / height, 150)
        let midX = (xs.max()! + xs.min()!) / 2, midY = (ys.max()! + ys.min()!) / 2
        return all.mapValues { p in
            CGPoint(x: size.width / 2 + (p.x - midX) * scale, y: size.height / 2 + (p.y - midY) * scale)
        }
    }
}

//the little card that pops up after you make an ionic bond: plays once, then goes away by itself
struct IonFormationPopup: View {
    @ObservedObject var viewModel: MoleculeBuilderVM

    var body: some View {
        if let formation = viewModel.ionFormationPopup {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Electron transfer", systemImage: "arrow.right.circle")
                        .font(.headline)
                    Spacer()
                    Button {
                        viewModel.dismissIonFormationPopup()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                }
                IonFormationView(formation: formation, start: formation.createdAt, showsCaption: false)
                    .frame(height: 130)
                    .id(formation.id) //a new bond restarts it from the beginning
                Text("Rewatch it anytime in Diagram → Ions")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 6)
            .task(id: formation.id) {
                //long enough to watch it play and read it, then it closes itself
                try? await Task.sleep(for: .seconds(5))
                if viewModel.ionFormationPopup?.id == formation.id {
                    withAnimation { viewModel.dismissIonFormationPopup() }
                }
            }
        }
    }
}

#Preview {
    //Ca gives one electron to each Cl
    let atoms = [
        Atom(idAtom: 1, idMolecule: nil, name: "Ca", xcoord: 0, ycoord: 0, zcoord: 0, charge: 2),
        Atom(idAtom: 2, idMolecule: nil, name: "Cl", xcoord: 0, ycoord: 0, zcoord: 0, charge: -1),
        Atom(idAtom: 3, idMolecule: nil, name: "Cl", xcoord: 0, ycoord: 0, zcoord: 0, charge: -1),
    ]
    let bonds = [
        Bond(idBond: 1, idMolecule: nil, idAtom1: 1, idAtom2: 2, bondType: .ionic),
        Bond(idBond: 2, idMolecule: nil, idAtom1: 1, idAtom2: 3, bondType: .ionic),
    ]
    IonFormationView(
        formation: IonFormation(atoms: atoms, bonds: bonds, transfers: [
            IonTransfer(cationID: 1, anionID: 2, electrons: 1),
            IonTransfer(cationID: 1, anionID: 3, electrons: 1),
        ]),
        start: Date()
    )
    .frame(height: 260)
    .padding()
}
