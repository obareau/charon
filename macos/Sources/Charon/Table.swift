import AppKit
import SwiftUI

/// Liste à sélection multiple. En AppKit : il faut distinguer « l'utilisateur a
/// touché cette ligne » (la faire entendre, même déjà sélectionnée) de « la liste a
/// été reconstruite » (se taire), ce que `List` ne permet pas.
struct Table: NSViewRepresentable {
    struct Column { let title: String; var width: CGFloat? = nil }      // nil : s'étire

    var columns: [Column]
    var rows: [[String]]
    /// Couleur de la dernière colonne, ligne par ligne.
    var tints: [Int] = []
    var label: String
    @Binding var selection: IndexSet
    var onTouch: (Int) -> Void
    var onDelete: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = TouchTable()
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.coordinator = context.coordinator
        table.style = .plain
        table.backgroundColor = NSColor(hex: Theme.well)
        table.rowHeight = 23
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel(label)
        for (i, c) in columns.enumerated() {
            let column = NSTableColumn(identifier: .init("\(i)"))
            column.title = c.title
            if let w = c.width { column.width = w; column.minWidth = w; column.maxWidth = w }
            table.addTableColumn(column)
        }
        if columns.count == 1 { table.headerView = nil }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = NSColor(hex: Theme.well)
        scroll.wantsLayer = true
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor(hex: Theme.edge).cgColor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? TouchTable else { return }
        let old = context.coordinator.parent
        context.coordinator.parent = self
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        if old.rows != rows || old.tints != tints || table.numberOfRows != rows.count { table.reloadData() }
        let wanted = selection.filteredIndexSet { $0 < rows.count }
        if table.selectedRowIndexes != wanted {
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            if let first = wanted.first { table.scrollRowToVisible(first) }
        }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: Table
        var updating = false, clicking = false

        init(_ parent: Table) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.rows.count }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, let index = Int(column.identifier.rawValue) else { return nil }
            let cell = table.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? {
                let cell = NSTableCellView(), text = NSTextField(labelWithString: "")
                cell.identifier = column.identifier
                text.font = NSFont(name: "Menlo", size: 12)
                text.lineBreakMode = .byTruncatingTail
                text.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(text)
                cell.textField = text
                NSLayoutConstraint.activate([
                    text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                    text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
                return cell
            }()
            cell.textField?.stringValue = parent.rows[row][index]
            let tinted = index == parent.columns.count - 1 && row < parent.tints.count
            cell.textField?.textColor = NSColor(hex: tinted ? parent.tints[row] : 0xE4DAC6)
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AmberRow() }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            parent.selection = table.selectedRowIndexes
            if !clicking, table.selectedRow >= 0 { parent.onTouch(table.selectedRow) }
        }
    }

    /// Sélection ambre : l'orange plein rendrait illisibles les couleurs d'état.
    private final class AmberRow: NSTableRowView {
        override func drawSelection(in dirtyRect: NSRect) {
            NSColor(hex: Theme.amber).setFill()
            bounds.fill()
        }
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    }

    final class TouchTable: NSTableView {
        weak var coordinator: Coordinator?

        override func mouseDown(with event: NSEvent) {
            let row = row(at: convert(event.locationInWindow, from: nil))
            if row >= 0 { coordinator?.parent.onTouch(row) }
            coordinator?.clicking = true
            super.mouseDown(with: event)
            coordinator?.clicking = false
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 49 where selectedRow >= 0: coordinator?.parent.onTouch(selectedRow)    // espace : rejouer
            case 51, 117: coordinator?.parent.onDelete?()                               // effacer
            default: super.keyDown(with: event)
            }
        }
    }
}
