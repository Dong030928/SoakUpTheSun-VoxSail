import Foundation

public struct InkBoard: Sendable {
    public private(set) var visible = [OverlayItem]()
    public private(set) var archived = [[OverlayItem]]()
    private var targetIndex = InkIndexStore()
    public init() {}

    public mutating func place(_ pins: [Pin], on monitor: Monitor, replace: Bool, follow: Bool, now: Date = Date()) {
        if replace { clear(now: now) }
        var stagger = InkStagger()
        var incoming = Set<String>()
        var captions = InkLabelReplacement(monitor:monitor)
        var targetsChanged = false
        for proposed in pins {
            let tracking = follow && proposed.style != .label && proposed.attachedTo == nil
            let pin = OverlayItem.aligned(proposed, on: monitor, with: visible, follows: tracking)
            // An edit of an existing ID never removes an adjacent note.
            if pin.style == .label, pin.attachedTo == nil, !visible.contains(where: { $0.id == pin.id }),
               let displaced = captions.displaced(by:pin,among:visible) {
                let ids = dependents(of:[displaced])
                remove(where:{ ids.contains($0.id) },remember:true,now:now,reconnect:false)
            }
            let position = visible.firstIndex { $0.id == pin.id }
            if pin.style != .pointer || position.map({ visible[$0].pin.style != .pointer }) == true {
                targetsChanged = true
            }
            if let position, visible[position].acceptsUpdate(pin, on: monitor, follow: tracking, now: now) {
                visible[position].replaceContent(with: pin, now: now)
                continue
            }
            var item = OverlayItem(pin, monitor: monitor, born: now, follow: tracking)
            if let position {
                let prior = visible[position]
                if prior.hidden || (prior.until ?? .distantFuture) <= now || !item.continuePath(from: prior) {
                    stagger.schedule(&item)
                }
                visible[position] = item
            } else {
                stagger.schedule(&item)
                visible.append(item)
            }
            incoming.insert(item.id)
        }
        while visible.count > 32, let oldest = visible.first {
            targetsChanged = true
            let group = links(to: oldest.id)
            visible.removeAll { group.contains($0.id) }
        }
        retie(fresh: incoming, reuseIndex: !targetsChanged)
    }

    public mutating func clear(_ id: String? = nil, remember: Bool = true, now:Date = Date()) {
        if let id {
            let ids = links(to: id)
            remove(where: { ids.contains($0.id) }, remember: remember, now:now)
        } else {
            remove(where: { _ in true }, remember: remember, now:now)
        }
    }
    mutating func recordOrigin(_ pins: [Pin], automatic: Bool, quiet: Bool) {
        let ids = Set(pins.map(\.id))
        for index in visible.indices where ids.contains(visible[index].id) {
            visible[index].automaticResult = automatic
            visible[index].shapeOnly = quiet && visible[index].pin.style != .label
        }
    }

    /// A second point_out also calls itself "finding". Preserve the previous
    /// answer for comparison without reusing its handle for a different target.
    func disambiguate(_ batch: [Pin], keeping kept: Set<UUID>, on display: Monitor) -> [Pin] {
        guard !batch.isEmpty, !visible.isEmpty else { return batch }
        var assigned = Set(visible.map(\.id)).union(batch.map(\.id))
        var translation: [String:String] = [:]
        for pin in batch {
            guard let old = visible.first(where: { $0.id == pin.id }),
                  kept.contains(old.revision) || !old.automaticResult || old.pin.lifetime == .pinned else { continue }
            if old.monitor == display, old.pin.style == pin.style, old.automaticResult,
               old.pin.lifetime != .pinned, old.pin.area.contains(pin.area.center) {
                continue
            }
            var n = 2
            let stem = String(pin.id.prefix(54))
            while !assigned.insert("\(stem)-\(n)").inserted { n += 1 }
            translation[pin.id] = "\(stem)-\(n)"
        }
        if translation.isEmpty { return batch }
        return batch.map { item in
            var pin = item
            pin.id = translation[item.id] ?? item.id
            if let parent = item.attachedTo { pin.attachedTo = translation[parent] ?? parent }
            return pin
        }
    }

    mutating func takeOwnership(_ change: AnnotationChange) {
        let target: String?
        switch change {
        case .style(let id, _, _, _, _): target = id
        case .relocate(let id, _): target = id
        case .edit(let id, _), .caption(let id, _, _): target = id
        }
        for index in visible.indices where target == nil || visible[index].id == target {
            visible[index].automaticResult = false
            visible[index].shapeOnly = false
        }
    }

    /// Archive one disjoint batch. A hand-edited child keeps its whole
    /// family, even if its original parent was an automatic suggestion.
    @discardableResult
    mutating func retireResults(keeping retained: Set<UUID> = [], now: Date = Date()) -> Bool {
        guard visible.contains(where: \.automaticResult) else { return false }
        let owned = Set(visible.lazy.filter {
            !$0.automaticResult || $0.pin.lifetime == .pinned || retained.contains($0.revision)
        }.map(\.id))
        let keep = Self.related(to: owned, in: visible, includingParents: true)
        guard keep.count < visible.count else { return false }
        remove(where: { !keep.contains($0.id) }, remember: true, now: now)
        return true
    }
    public mutating func expire(at date: Date = Date()) {
        let stale = Set(visible.compactMap { ($0.until ?? Date.distantFuture) <= date ? $0.id : nil })
        guard !stale.isEmpty else { pruneArchive(at:date); return }
        let ids = dependents(of: stale)
        remove(where: { ids.contains($0.id) }, remember: true, now:date)
    }
    public mutating func restore(on monitor: Monitor, now: Date = Date()) throws {
        try restore(on: [monitor], now: now)
    }
    public mutating func restore(on monitors: [Monitor], id: String? = nil, now: Date = Date()) throws {
        pruneArchive(at:now)
        guard
            let index = archived.lastIndex(where: { group in
                id.map { key in group.contains { $0.id == key } } ?? true
            })
        else { throw SailError("暂时没有可回看的标注。") }
        let source = archived[index]
        let ids = id.map { Self.related(to: [$0], in: source, includingParents: true) } ?? Set(source.map(\.id))
        let selected = source.filter { ids.contains($0.id) }
        guard selected.allSatisfy({ monitors.contains($0.monitor) }) else {
            throw SailError("之前标注的显示器已断开或位置已改变。")
        }
        guard !visible.contains(where: { ids.contains($0.id) }) else {
            throw SailError("已有相同编号的新标注。为避免覆盖，已保留现在的内容。")
        }
        guard visible.count + selected.count <= 32 else { throw SailError("请先清除部分标注，再恢复之前的内容。") }

        // Restore the saved placement as a unit. Re-running normal placement
        // one label at a time could displace or archive a newer nearby label.
        archived[index].removeAll { ids.contains($0.id) }
        if archived[index].isEmpty { archived.remove(at: index) }
        var stagger = [UInt32: InkStagger]()
        for saved in selected {
            var pin = saved.pin
            pin.lifetime = .reading
            var item = OverlayItem(pin, monitor: saved.monitor, born: now)
            item.manuallyPositioned = saved.manuallyPositioned
            item.automaticResult = saved.automaticResult
            item.shapeOnly = saved.shapeOnly
            stagger[saved.monitor.id, default: InkStagger()].schedule(&item)
            visible.append(item)
        }
        retie(fresh: ids)
    }

    public mutating func revise(_ change: AnnotationChange, now: Date = Date()) throws {
        func index(_ id: String) throws -> Int {
            guard let i = visible.firstIndex(where: { $0.id == id }) else { throw SailError("要修改的标注已消失。") }
            return i
        }
        switch change {
        case .caption(let id, _, _), .edit(let id, _):
            let i = try index(id)
            let original = visible[i].pin.caption
            let patch: CaptionPatch
            switch change {
            case .edit(_, let requested): patch = requested
            case .caption(_, let line, let value): patch = try .legacy(value, line: line, in: original)
            default: return
            }
            let replacement = try patch.applying(to: original)
            if replacement.isEmpty && visible[i].pin.style == .label {
                let ids = dependents(of:[id])
                remove(where:{ ids.contains($0.id) },remember:true,now:now)
            } else {
                visible[i].write(replacement,now:now)
                targetIndex = InkIndexStore()
            }
        case .relocate(let id, let center):
            let i = try index(id)
            guard center.valid else { throw SailError("标注位置无效。") }
            visible[i].connection = nil
            visible[i].manuallyPositioned = true
            visible[i].revision = UUID()
            visible[i].follows = false
            shift(id: id, center: center, tracking: false)
        case .style(let id, let ink, let size, let background, let plate):
            if let id { _ = try index(id) }
            if plate != nil { targetIndex = InkIndexStore() }
            for i in visible.indices where id == nil || visible[i].id == id {
                if let ink { visible[i].pin.ink = ink }
                if let size { visible[i].pin.lettering = size }
                if let background { visible[i].pin.background = background }
                if let plate { visible[i].pin.plate = plate }
            }
        }
    }

    public mutating func follow(_ tracking: TrackingResult, id: String, version: UUID, original: Spot) {
        guard let item = visible.first(where: { $0.id == id }), item.revision == version, item.follows else { return }
        switch tracking {
        case .stationary:
            shift(id: id, center: original, tracking: true)
        case .shifted(let p):
            shift(id: id, center: p, tracking: true)
        case .hidden, .ambiguous:
            guard !item.hidden else { return }
            let ids = dependents(of: [id])
            for i in visible.indices where ids.contains(visible[i].id) { visible[i].hidden = true }
            retie()
        case .unavailable:
            break
        }
    }

    /// Attachment groups are display-local. Clear and recall operate on the
    /// family. Movement or timeout propagates downwards only. A visited set
    /// also makes malformed cycles finite.
    private static func related(to roots: Set<String>, in items: [OverlayItem], includingParents: Bool) -> Set<String> {
        guard !roots.isEmpty else { return [] }
        let locations = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.monitor) })
        var adjacency = [String: [String]]()
        for item in items {
            guard let parent = item.pin.attachedTo, locations[parent] == item.monitor else { continue }
            adjacency[parent, default: []].append(item.id)
            if includingParents { adjacency[item.id, default: []].append(parent) }
        }
        var reached = roots, queue = Array(roots)
        while let item = queue.popLast() {
            for id in adjacency[item] ?? [] where reached.insert(id).inserted { queue.append(id) }
        }
        return reached
    }
    private func links(to id: String) -> Set<String> {
        Self.related(to: [id], in: visible, includingParents: true)
    }
    private func dependents(of roots: Set<String>) -> Set<String> {
        Self.related(to: roots, in: visible, includingParents: false)
    }
    private mutating func shift(id: String, center: Spot, tracking: Bool) {
        guard center.valid, let root = visible.first(where: { $0.id == id }) else { return }
        let from = root.pin.area.center
        if tracking && root.alreadyFollowing(center) { return }
        let ids = dependents(of: [id])
        for i in visible.indices where ids.contains(visible[i].id) {
            visible[i].translate(root: from, to: center, tracking: tracking)
        }
        retie()
    }

    private mutating func retie(fresh: Set<String> = [], reuseIndex: Bool = false) {
        if !reuseIndex { targetIndex = InkIndexStore() }
        let arrows = visible.indices.filter {
            let item = visible[$0]
            return item.pin.style == .pointer && !item.follows && !item.manuallyPositioned
        }
        guard !arrows.isEmpty else { return }
        var visibilityChanged = false
        for i in arrows {
            let arrow = visible[i], monitor = arrow.monitor
            if let parent = arrow.pin.attachedTo,
               visible.contains(where: { $0.id == parent && $0.monitor == monitor && $0.hidden }) { continue }
            let index = targetIndex.index(on: monitor, items: visible)
            if arrow.connection == nil || fresh.contains(arrow.id) {
                visible[i].connection = InkConnection(arrow, index: index)
            } else if !fresh.isEmpty {
                visible[i].connection?.complete(in: index)
            }
            guard let tie = visible[i].connection else { continue }
            let ends = tie.projected(in: index)
            if (ends == nil) != arrow.hidden {
                visibilityChanged = true
                let ids = dependents(of: [arrow.id])
                for child in visible.indices where ids.contains(visible[child].id) { visible[child].hidden = ends == nil }
            }
            guard let (origin, tip) = ends else { continue }
            var projected = arrow.pin
            projected.origin = origin
            projected.area = projected.area.moving(center: tip)
            if projected != arrow.pin {
                visible[i].pin = projected
                if fresh.contains(arrow.id) { visible[i].schedule() }
            }
        }
        if visibilityChanged { targetIndex = InkIndexStore() }
    }

    private mutating func pruneArchive(at now:Date) {
        archived.removeAll { ($0.first?.inArchiveUntil ?? .distantPast) <= now }
    }

    // One deadline per removal. Recovering an attachment later must not
    // leave its parent or sibling with a different retention clock.
    private mutating func archive(_ group: [OverlayItem], at now: Date) {
        var saved = group
        let deliberate = group.contains { $0.pin.lifetime == .pinned || $0.manuallyPositioned }
        let longest = group.compactMap { item in item.until.map { $0.timeIntervalSince(item.writtenAt) } }.max() ?? 0
        let characters = group.reduce(0) { $0 + $1.pin.caption.count }
        // Allow time to return to the task and reread a removed explanation.
        // Brief strokes need less time than paragraphs or manually placed pins.
        let reading = max(60, longest * 4, Double(characters) * 2)
        let ceiling = OverlayItem.archivePrivacyLimit
        let deadline = now + (deliberate ? ceiling : min(reading, ceiling))
        for index in saved.indices { saved[index].archive(at: now, until: deadline) }
        archived.append(saved)

        // Reserve room for two complete visible boards. A removed batch also
        // costs a minimum navigation entry, even if it is a single dot.
        let unit = MemoryLayout<OverlayItem>.stride
        var remaining = 2 * 32 * unit
        var retained = [[OverlayItem]]()
        for batch in archived.reversed() {
            let cost = max(6 * unit, batch.reduce(0) { $0 + $1.archiveBytes })
            guard retained.isEmpty || cost <= remaining else { continue }
            retained.append(batch)
            remaining -= cost
        }
        archived = Array(retained.reversed())
    }
    private mutating func remove(where matches: (OverlayItem) -> Bool, remember: Bool, now: Date, reconnect: Bool = true) {
        pruneArchive(at:now)
        let gone = visible.filter(matches)
        if remember && !gone.isEmpty { archive(gone, at: now) }
        if !gone.isEmpty {
            visible.removeAll(where: matches)
            if reconnect { retie() }
        }
    }
}

extension InkBoard {
    /// Bind an edit to the exact revision that was shown to the model.
    /// Clearing or shifting a root also changes its attached labels.
    func checkEdit(_ action:SailAction, offered:[OverlayItem], on display:Monitor, now:Date = Date(), includeHidden:Bool = false) throws {
        let key:String?
        switch action {
        case .erase(let id), .revise(.style(let id,_,_,_,_)): key = id
        case .revise(.caption(let id,_,_)), .revise(.edit(let id,_)), .revise(.relocate(let id,_)): key = id
        default: return
        }
        guard let key, visible.contains(where:{ $0.id == key }) else {
            throw ProposalError("请使用当前 marks 中的一个标注编号。")
        }
        let group = links(to:key)
        guard visible.filter({ group.contains($0.id) }).allSatisfy({
            $0.monitor == display && (includeHidden || !$0.hidden) && ($0.until ?? .distantFuture) > now && offered.contains($0)
        }) else { throw ProposalError("标注已变化，请根据最新画面和 marks 重新选择。") }
    }
}
