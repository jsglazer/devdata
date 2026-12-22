import DevDataCore
import DevDataSQL

public enum SQLStatement {
    public enum Outcome: Sendable {
        case rows(QueryResult)
        /// Nothing is changed yet. `EditSession.apply` does that.
        case changes(ProposedChanges, notes: [String])
    }

    /// Runs a SELECT, UPDATE or DELETE. Changes are made on a copy and returned for a preview. Call it in a background task.
    public static func run(_ sql: String, on snapshot: EditSession.Snapshot, naIsText: Bool, memory: MemoryGuard) throws -> Outcome {
        let receiver = Receiver(ChangeCollector(snapshot))
        let (result, isChange) = try Run(snapshot.file, naIsText: naIsText, memory: memory, receiver: receiver).run(sql)
        return isChange ? .changes(receiver.collector.finish(), notes: result.notes) : .rows(result)
    }

    private final class Receiver: ChangeReceiver {
        private(set) var collector: ChangeCollector
        init(_ collector: ChangeCollector) { self.collector = collector }

        func delete(_ row: RowID) { collector.delete(row) }
        func update(_ row: RowID, column: Int, to new: String?, staysAsItIs: Bool) throws {
            if staysAsItIs { collector.find(row) } else { try collector.update(row, column: column, to: new) }
        }
    }
}
