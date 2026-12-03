//
//  molecule.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 9/17/26.
//

struct Molecule: Codable {
    let idMolecule: Int
    let idUser: Int
    let name: String
    var metal: String? = nil //"Na", "Cu"... when this is a saved metal (metallic bonding); nil for normal molecules
}

extension Molecule: Identifiable {
    var id: Int { idMolecule }
}

struct MoleculeUpdate: Codable {
    let name: String
    var metal: String? = nil
}

struct MoleculeCreate: Codable {
    let idUser: Int
    let name: String
    var metal: String? = nil
}

//extension Molecule {
//    static let sample = Molecule (idMolecule : 1, idUser: 1, name: "Water")
//}
