import DevDataSQL
import DevStyleKit
import SwiftUI

/// The names that can be used, and the rule for comparing.
struct SQLHelp: View {
    @Environment(\.dsTheme) private var theme
    let names: SQLNames

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tables and Columns").bold()
                ForEach(names.tables, id: \.name) { table in
                    Text("\(SQLModel.quoted(table.name)): \(table.columns.map(SQLModel.quoted).joined(separator: ", "))").font(theme.monoFont)
                }
                Text("Comparing Values").bold().padding(.top, 6)
                ForEach(SQL.rule, id: \.self) { Text($0) }
                #if os(macOS)
                    Text("Changing Values").bold().padding(.top, 6)
                    Text("In JSON a number stays a number and text stays text where possible. The preview marks every value that would get another type.")
                    Text("A null or missing JSON value gets the type of the other values in its column.")
                    Text("Deleting a JSON row also deletes comments on its line and directly above it.")
                #endif
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .font(theme.uiFont)
        .sheetSize(width: 460, height: 420)
    }
}
