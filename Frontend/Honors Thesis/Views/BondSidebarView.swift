//
//  BondSidebarView.swift
//  Honors Thesis
//
//  Created by Miriam Abecasis on 9/22/26.
//

import SwiftUI

struct BondSidebarView: View {
    @ObservedObject var viewModel: MoleculeBuilderVM
    //vertical = sidebar (Vision Pro, iPad, Mac) and horizontal = a row across the top/bottom (iPhone)
    var axis: Axis = .vertical

    var body: some View {
        if axis == .horizontal {
            //iPhone: the row scrolls sideways, since 5 buttons don't fit across
            ScrollView(.horizontal, showsIndicators: false) {
                buttons
            }
        } else {
            buttons
        }
    }

    private var buttons: some View {
        let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text("Bonds")
                .font(.headline)
            ForEach(BondType.covalent + [.ionic], id: \.self) { type in
                Button {
                    viewModel.toggleBondType(type) // tap again to turn it off
                } label: {
                    Text(type.rawValue.capitalized)
                        .frame(width: axis == .vertical ? 80 : 66, height: 44) //a bit narrower in the iPhone row so all 4 fit
                        .background(viewModel.selectedBondType == type ? Color.green.opacity(0.4) : Color.gray.opacity(0.2))
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
            //metallic: a mode, not a bond between two atoms. tap a metal to see its electron sea
            Button {
                viewModel.toggleMetallicMode()
            } label: {
                Text("Metallic")
                    .frame(width: 80, height: 44)
                    .background(viewModel.isMetallicMode ? Color.green.opacity(0.4) : Color.gray.opacity(0.2))
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)
            if axis == .vertical { Spacer() }
        }
        .padding(axis == .vertical ? 16 : 8)
        .frame(width: axis == .vertical ? 120 : nil)
    }
}
