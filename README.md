# DevData

[![GitHub release](https://img.shields.io/github/v/release/jsglazer/devdata?logo=github)](https://github.com/jsglazer/devdata/releases) [![License](https://img.shields.io/badge/License-MIT-blue.svg)](https://github.com/jsglazer/devdata/blob/main/LICENSE) [![Made with Claude](https://img.shields.io/badge/Made_with-Claude-D97756?logo=anthropic)](https://claude.ai) [![CI](https://github.com/jsglazer/devdata/actions/workflows/ci.yml/badge.svg)](https://github.com/jsglazer/devdata/actions/workflows/ci.yml) [![CodeQL](https://github.com/jsglazer/devdata/actions/workflows/codeql.yml/badge.svg)](https://github.com/jsglazer/devdata/actions/workflows/codeql.yml) [![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/jsglazer/devdata/badge)](https://securityscorecards.dev/viewer/?uri=github.com/jsglazer/devdata)

A native table editor for CSV, JSON and JSONC files on Mac, iPhone and iPad, and a companion to [DevDraw](https://github.com/jsglazer/dev-draw). Its first rule: a save changes only the values you edited, and every other byte of the file stays as it was.

**Status:** in development. Version 1.0.14 has all six planned milestones. The Mac app does everything below; the iPhone and iPad app shows, filters and queries files and changes one value at a time.

**Download:** the Mac app is on the [releases page](https://github.com/jsglazer/devdata/releases). The iPhone and iPad app has to be built from source, see [Build](#build).

## What works now

- **Open** CSV (comma or semicolon), JSON and JSONC files, in UTF-8, UTF-16, Windows-1252 or Latin-1. If the encoding is unclear, DevData asks. A malformed file is refused with the line number, never repaired.
- **Scroll** tables of up to 1 million rows. **Test Files** in the toolbar makes one to try.
- **DevDraw drawings**: open a `.devdraw` file to list its linked data files, their queries and the stored results. **Copy as DevDraw Query** copies a query, ready to paste into another drawing.

On iPhone and iPad also:

- **Table, Tree and SQL** are three pages of the open file. The tree shows every value of a JSON or JSONC file; tap an object or list to open and close it.
- **Change one value**: tap it, type, and press Done. A value that does not fit, such as text in place of a number, is refused with the reason. Nothing typed is "corrected". Rows and columns cannot be added, deleted or moved, several cells cannot be selected, and there is no `UPDATE` or `DELETE` in the app.
- **Save, Undo, Review Changes, Restore Previous Version and Refresh** work as on the Mac. Unsaved changes are kept if the system ends the app, and the start screen offers them again.
- **SQL**: `SELECT`, typed or saved. Saved queries are the same on all devices.
- **Filter** with a regular expression, in all columns or one.
- **Drawings** are listed but cannot be changed. **Open File** opens a linked file.
- **Edit in DevData** links open the file here, see [Docs/LINKS.md](Docs/LINKS.md).

On the Mac also:

- **Open from the Finder** or another app, with Open With or `open -a DevData file.csv`. Each file opens in a new tab, and a file that is open already comes to the front. **File > Open Recent** lists the last 20 files, also after a restart. Command-W closes the current tab.
- **Refresh** (Command-R) reads the file again if another program changed it. The filter and the SQL pane stay. If you have unsaved changes, nothing is replaced.
- **Edit a value**: double-click it, or press Return on a selected cell or row. Return and Tab accept, Option-Return makes a line break, Escape cancels. Nothing typed is "corrected". In JSON a number stays a number and text stays text. A `null` or missing value gets the type of the other values in its column.
- **Select cells**: click one, then drag, Shift-click or press Shift with the arrow keys to select more beside and below it. With the Command key the arrow keys go to the edge of the table. A click on a row number selects the whole row.
- **Cut, copy, paste and clear cells** with the usual keys, the Edit menu or the context menu. The Delete key empties selected cells. One copied value, or a block that fits evenly, fills all selected cells. Cells go to and from spreadsheets as tab-separated text. If one cell cannot take its value, or there is not enough room, nothing is changed and DevData says why.
- **Fill Down** (Command-D) copies the first selected row of cells into those below it, and **Fill Right** (Option-Command-R) the first column into those to its right. A single cell gets the value above it or to its left.
- **Delete rows**: click their row numbers and press Delete, or use the context menu. A deleted JSON row takes along the comments on its line and directly above it. **Add rows** with Option-Command-N. A new JSON row has the names of the row it is added below, each `null` until you fill it in.
- **Insert, delete and move columns** of a CSV file: right-click a column's name or any of its cells. A new column gets the name you type and empty cells.
- **JSON tree** (Option-Command-J, or Table/Tree beside the filter): shows and edits every value, however deep it is. The arrow keys open and close, Return edits. A JSON file without a list of objects, such as a settings file, opens as a tree.
- **SQL** (Option-Command-S): `SELECT` shows its rows below the statement. `UPDATE` and `DELETE` first list every change, and **Apply** makes exactly those changes as one undo step. Nothing is written until you save. The statements that were carried out are listed at the bottom of the window until you close it.
- **Saved queries**: the Queries menu in the SQL pane saves a statement under a name and runs it later. A saved `UPDATE` or `DELETE` shows its preview like any other.
- **Edit the queries of a drawing**: add, change, rename and remove them, and see the result while you type. Saving changes only the queries and their stored results; every other byte of the drawing stays.
- **Copy SQL for DevDraw**: Queries > Copy as DevDraw Query puts a simple `SELECT` into DevDraw's language, if both give the same result. If not, DevData says what prevents it.
- **Edit in DevData** in DevDraw opens the data file here. The link is described in [Docs/LINKS.md](Docs/LINKS.md).
- **Undo and redo** every change, also after saving.
- **Filter** the rows with a regular expression, in all columns or one. Each cell is searched on its own, so `^` and `$` are its start and end.
- **Review Changes** lists every unsaved change as old and new value. **Save** is the only thing that writes to your file.
- **Restore Previous Version** brings back any version of the last 30 days.
- **After a crash** DevData offers the unsaved changes when you open the file again.

## SQL

- The table is called `data`. Lists inside one JSON file are tables with their own names and can be joined. `rowid` is the row number. The help button in the pane lists all names.
- Two numbers compare as numbers, so 10 is greater than 9 and 0.50 equals 0.5. A number comes before any other text, and upper and lower case differ.
- Blank cells, `NA` and JSON `null` are `NULL`. **NA is missing** can be switched off for a file where NA is an ordinary text. DevData remembers this; the file does not change.
- A statement works on all rows, also those that the filter hides, and on your unsaved changes.
- In JSON the preview marks every value that would get another type, such as number → text.
- Only one `SELECT`, `UPDATE` or `DELETE` at a time. Everything else is refused, and a statement that runs too long can be stopped.
- The iPhone and iPad app has `SELECT` only. The code for `UPDATE` and `DELETE` is not part of it.

## Saved queries

- Each data file has its own small file with queries, in DevData's folder in iCloud. Without iCloud the queries stay on the device and go to iCloud when it is back.
- If two devices change the same query, both versions are kept. One of them gets the name "name (2)".
- DevData finds the queries of a file by its place, its name and its columns, so they are still there after a rename or a move. It attaches them by itself only if exactly one set fits. Otherwise it asks. **Queries > Use Queries of Another File** attaches a set by hand.
- Queries are never deleted because a file was not found.

## Drawings

- The result of an edited query is computed by DevDraw's own code from the data file as it is saved on the disk. If that file cannot be read, the old result stays and DevData says so.
- A query that a label uses keeps its name, because the label would lose it.
- DevData asks for the folder of a linked file if it has no access to it yet.

## How saving works

1. The new content is the original bytes with only the edited values and rows replaced. A new row gets the line ending of the row before it. If columns were inserted, deleted or moved, each remaining value is copied to its new place byte for byte. The new content is read again and checked.
2. If the file on disk is no longer the one that was opened, nothing is written and you choose which version to keep. The other one is kept as a copy, beside the file if DevData may write there. Otherwise it is in DevData's own folder, on iPhone and iPad in the Files app under On My iPhone > DevData > Conflict Copies.
3. The previous version is backed up for 30 days. The backups of one file take up at most 2 GB; beyond that the oldest go first, but the newest always stays. Without a backup there is no save.
4. The new file is written completely beside the old one, read back, and only then put in its place.

## Limits

- A `.json` file with comments or trailing commas is refused; rename it to `.jsonc`.
- JSON is shown as a table only if it is a list of objects, or has one directly inside its outer object. The table shows the first such list, and rows can be added only there.
- Columns can be inserted, deleted and moved only in CSV files, and the name of a column cannot be changed afterwards.
- Selected cells always form one block. A paste never adds rows or columns. With a filter, copying, pasting and filling work on the rows that are shown.
- In JSON a cleared value becomes `null`, or goes away if the row did not have its name before. Objects and lists cannot be cleared, filled or pasted over.
- In JSON, names cannot be changed, added or removed, and objects and lists cannot be typed in. Comments are kept but not shown.
- Previous versions are kept on the device that saved the file.
- Files are linked to a drawing in DevDraw, not here.
- macOS 15, iOS 18 or later.

## Build

`Package.swift` holds the logic: `DevDataCore` (pure), `DevDataFiles` (the disk), `DevDataSQL` (`SELECT`, with the SQLite of the system), `DevDataSQLChanges` (`UPDATE` and `DELETE`, linked by the Mac app only), `DevDataDrawings` (DevDraw drawings and queries, checked with DevDraw's own code) and `DevDataSamples` (test files). The apps are in `App/`, generated by XcodeGen.

```sh
swift test
DEVDATA_SCALE=1 swift test -c release -Xswiftc -enable-testing --scratch-path .build/scale --filter DevDataScaleTests   # 1 million rows
cd App && xcodegen generate
xcodebuild test -project DevData.xcodeproj -scheme DevData-macOS -destination 'platform=macOS'
```

`./MakeiOSDeploy.sh` builds the iPhone and iPad app and installs it on connected devices.

## License

MIT
