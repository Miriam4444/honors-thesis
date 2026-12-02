//
//  atom.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 9/17/26.
//

struct Atom: Codable {
    let idAtom: Int
    let idMolecule: Int?
    let name: String
    let xcoord: Float
    let ycoord: Float
    let zcoord: Float
    var charge: Int = 0 //+1 for Na+, -1 for Cl-, 0 for most atoms

    //a copy of this atom at a new spot (keeps its charge and everything else)
    func moved(to x: Float, _ y: Float, _ z: Float) -> Atom {
        Atom(idAtom: idAtom, idMolecule: idMolecule, name: name, xcoord: x, ycoord: y, zcoord: z, charge: charge)
    }

    //a copy of this atom with a different charge
    func withCharge(_ newCharge: Int) -> Atom {
        Atom(idAtom: idAtom, idMolecule: idMolecule, name: name, xcoord: xcoord, ycoord: ycoord, zcoord: zcoord, charge: newCharge)
    }
}

//reading atoms from the backend: molecules saved before charges existed don't have one, so it's 0
extension Atom {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        idAtom = try c.decode(Int.self, forKey: .idAtom)
        idMolecule = try c.decodeIfPresent(Int.self, forKey: .idMolecule)
        name = try c.decode(String.self, forKey: .name)
        xcoord = try c.decode(Float.self, forKey: .xcoord)
        ycoord = try c.decode(Float.self, forKey: .ycoord)
        zcoord = try c.decode(Float.self, forKey: .zcoord)
        charge = try c.decodeIfPresent(Int.self, forKey: .charge) ?? 0
    }
}

struct AtomCreate: Codable {
    let idMolecule: Int?
    let name: String
    let xcoord: Float
    let ycoord: Float
    let zcoord: Float
    var charge: Int = 0
}

//extension Atom {
//    static let sampleOxygen = Atom(idAtom: 1, idMolecule: 1, name: "O", xcoord: 0.0, ycoord: 0.0, zcoord: 0.0)
//    static let sampleHydrogen1 = Atom(idAtom: 2, idMolecule: 1, name: "H", xcoord: 1.0, ycoord: 1.5, zcoord: 1.0)
//    static let sampleHydrogen2 = Atom(idAtom: 3, idMolecule: 1, name: "H", xcoord: -1.0, ycoord: 1.0, zcoord: -1.0)
//}
