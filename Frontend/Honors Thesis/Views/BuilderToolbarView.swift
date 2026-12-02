//
//  BuilderToolbarView.swift
//  Honors Thesis
//
//delete mode + what a drag moves (one atom or the whole molecule) + the status line.
//isCompact = stacked up to fit inside the vision pro sidebar
//not compact = one wide row under the molecule on iPad/Mac

import SwiftUI

struct BuilderToolbarView: View {
    @ObservedObject var viewModel: MoleculeBuilderVM
    var isCompact = false

    var body: some View {
        if isCompact {
            VStack(alignment: .leading, spacing: 10) {
                deleteButton
                    .frame(maxWidth: .infinity)
                chargeButtons
                moveModePicker
                statusText
            }
        } else {
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    deleteButton
                    chargeButtons
                    moveModePicker
                        .frame(width: 240)
                }
                statusText
                    .frame(width: 380)
            }
            .padding(14)
        }
    }

    private var deleteButton: some View {
        Button {
            viewModel.toggleDeleteMode()
        } label: {
            Label(viewModel.isDeleteMode ? "Deleting" : "Delete", systemImage: "trash")
                .frame(minWidth: 110)
        }
        .buttonStyle(.borderedProminent)
        .tint(viewModel.isDeleteMode ? .red : .gray)
    }

    //+ / - charge tools: pick one, then tap atoms to make them more positive / negative
    private var chargeButtons: some View {
        HStack(spacing: 8) {
            ChargeToolButton(viewModel: viewModel, change: +1)
            ChargeToolButton(viewModel: viewModel, change: -1)
        }
    }

    private var moveModePicker: some View {
        Picker("Drag moves", selection: $viewModel.moveMode) {
            ForEach(MoveMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private var statusText: some View {
        Text(viewModel.statusMessage)
            .font(.callout)
            .foregroundStyle(statusColor)
            .multilineTextAlignment(isCompact ? .leading : .center)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true) //wrap instead of cutting off
    }

    private var statusColor: Color {
        if viewModel.isDeleteMode { return .red }
        switch viewModel.validationState {
        case .valid: return .green
        case .invalid: return .red
        case .notChecked: return .secondary
        }
    }
}

//one charge tool button. used here and in the iPhone controls
struct ChargeToolButton: View {
    @ObservedObject var viewModel: MoleculeBuilderVM
    let change: Int //+1 or -1

    var body: some View {
        let isOn = viewModel.chargeTool == change
        Button {
            viewModel.toggleChargeTool(change)
        } label: {
            Image(systemName: change > 0 ? "plus.circle" : "minus.circle")
                .accessibilityLabel(change > 0 ? "Add positive charge" : "Add negative charge")
        }
        .buttonStyle(.borderedProminent)
        .tint(isOn ? (change > 0 ? .orange : .blue) : .gray)
    }
}

#Preview {
    BuilderToolbarView(viewModel: MoleculeBuilderVM())
}
