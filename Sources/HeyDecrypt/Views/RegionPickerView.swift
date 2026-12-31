import SwiftUI

struct RegionPickerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var results: [String] {
        let all = StoreRegion.sortedCodes()
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { code in
            code.localizedCaseInsensitiveContains(query) ||
            StoreRegion.name(code).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            Section {
                SearchField(placeholder: "Search Regions", text: $search)
            }
            if results.isEmpty {
                Text("No regions found.")
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(results, id: \.self) { code in
                        Button {
                            model.setStoreRegion(code)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Text(StoreRegion.flag(code))
                                    .accessibilityHidden(true)
                                Text(StoreRegion.name(code))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(code)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                if code == model.storeRegion {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("\(results.count) \(results.count == 1 ? "Region" : "Regions")")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Region")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
