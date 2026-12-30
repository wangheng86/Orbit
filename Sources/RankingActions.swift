import AppKit

extension MapView {
    // Resolve against the scanned directory, never the localized title or a
    // synthetic breadcrumb. Reject commands from a previous scan.
    func diskURL(_ node:Node)->URL? {
        guard let source,node.groupStart == nil,root.contains(node) else {return nil}
        let target = node.summaryRow ? node.parent ?? node : node
        return target.path.dropFirst().reduce(recentURL ?? source) { url,part in
            url.appendingPathComponent(part.name,isDirectory:part.folder)
        }
    }
    var realDirectory:Node {grouped ? current.parent ?? current : current}
}

final class RankActionMenu:NSMenu {
    var originInWindow:P?
}

extension RankPanel:NSMenuItemValidation {
    static func actionButton(_ symbol:String,_ label:String)->NSButton {
        let button = NSButton(image:NSImage(systemSymbolName:symbol,accessibilityDescription:label)!,
                              target:nil,action:nil)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = .controlAccentColor
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }
    @objc private func previousVisit() {map?.navigate(.back)}
    @objc private func nextVisit() {map?.navigate(.forward)}
    @objc func returnToParent() {map?.up()}
    @objc func openDirectory() {
        guard let map,let url = map.diskURL(map.realDirectory) else {return}
        if !NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:url.path) {
            unavailable(url)
        }
    }
    private func unavailable(_ url:URL) {
        guard let window else {return}
        let alert = NSAlert()
        alert.messageText = "无法在 Finder 中显示此项目"
        alert.informativeText = url.path+"\n项目可能已移动，或当前没有访问权限。"
        alert.beginSheetModal(for:window)
    }
    func reveal(_ node:Node) {
        guard let url = map?.diskURL(node) else {return}
        guard FileManager.default.fileExists(atPath:url.path) else {unavailable(url);return}
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    private func targetNode(_ item:NSMenuItem)->Node? {
        guard let map else {return nil}
        if let node = item.representedObject as? Node {return node}
        if !isHidden,window?.firstResponder === rows,let selected = map.rankedNode(rows.selectedRow) {
            return selected
        }
        if let hover = map.hover,hover.groupStart == nil {return hover}
        return map.realDirectory
    }
    @objc func editAssociation(_ item:NSMenuItem) {
        guard let map,let window,let node = item.representedObject as? Node else {return}
        ProjectBindings.edit(node,in:map,parent:window)
    }
    @objc private func askAboutItem(_ item:NSMenuItem) {
        map?.workspace.ask(item.representedObject as? Node)
    }
    @objc private func revealItem(_ item:NSMenuItem) {
        if let node = targetNode(item) {reveal(node)}
    }
    @objc private func copyItem(_ item:NSMenuItem) {
        guard let node = targetNode(item),let url = map?.diskURL(node) else {return}
        let value = item.tag == 1 ? url.lastPathComponent : url.path
        copy(value,name:item.tag == 1,to:.general)
    }
    func copy(_ value:String,name:Bool,to pasteboard:NSPasteboard) {
        pasteboard.clearContents()
        if pasteboard.setString(value,forType:.string) {
            map?.footer.confirm(name ? "已复制名称" : "已复制路径")
        }
    }
    @objc private func navigate(_ item:NSMenuItem) {
        guard let node = item.representedObject as? Node,let map,map.root.contains(node) else {return}
        map.go(node.folder ? node : node.parent)
    }
    func validateMenuItem(_ item:NSMenuItem)->Bool {
        guard let map,map.source != nil,!cleaning else {return false}
        if item.action == #selector(undoPending) {return pending.canUndo}
        if item.action == #selector(openPending) {return !reviewing && !map.scanning}
        if item.action == #selector(changePending(_:)) {
            let nodes = targets(item.representedObject as? Node)
            return !nodes.isEmpty && nodes.allSatisfy{map.root.contains($0) && $0 !== map.root && $0.groupStart == nil && !$0.summaryRow}
        }
        if item.action == #selector(previousVisit) {return map.navigationEnabled && map.history.canBack}
        if item.action == #selector(nextVisit) {return map.navigationEnabled && map.history.canForward}
        if item.action == #selector(returnToParent) {return map.current !== map.root}
        return targetNode(item).map{map.root.contains($0)} ?? false
    }
    func actions(for node:Node? = nil,origin:P? = nil)->NSMenu {
        let menu = RankActionMenu(title:"操作")
        menu.originInWindow = origin
        @discardableResult
        func add(_ title:String,_ selector:Selector,_ icon:String,_ key:String = "")->NSMenuItem {
            let item = menu.addItem(withTitle:title,action:selector,keyEquivalent:key)
            item.image = NSImage(systemSymbolName:icon,accessibilityDescription:nil)
            item.target = self
            item.representedObject = node
            return item
        }
        if let node {
            if node.folder {add("进入文件夹",#selector(navigate),"folder")}
            else if node.parent !== map?.realDirectory {
                add("前往所在目录",#selector(navigate),"arrow.turn.down.right")
            }
        } else {
            add("后退",#selector(previousVisit),"chevron.backward","[")
            add("前进",#selector(nextVisit),"chevron.forward","]")
            add("返回上一级",#selector(returnToParent),"arrow.up",String(UnicodeScalar(NSUpArrowFunctionKey)!))
            add("在 Finder 中打开当前目录",#selector(openDirectory),"folder")
            menu.addItem(.separator())
        }
        let selection = targets(node)
        let remove = node != nil && !selection.isEmpty && selection.allSatisfy(isPending)
        let suffix = node != nil && selection.count > 1 ? "（\(selection.count) 项）" : ""
        let whole = node?.folder == true && map?.recentScope != nil ? "（整个文件夹）" : ""
        add(remove ? "从待清理中移除"+suffix : "加入待清理"+suffix+whole,#selector(changePending(_:)),remove ? "shippingbox" : "shippingbox.fill",remove ? "" : "\u{7f}").tag = remove ? 1 : 0
        if node == nil {
            add("查看待清理",#selector(openPending),"shippingbox")
            add("撤销待清理更改",#selector(undoPending),"arrow.uturn.backward","z")
        }
        menu.addItem(.separator())
        if let map,let node,ProjectBindings.path(node,in:map) != nil {
            add("关联到应用或项目…",#selector(editAssociation(_:)),"link")
        }
        add("询问 AI…",#selector(askAboutItem(_:)),"sparkles")
        add("在 Finder 中显示",#selector(revealItem),"magnifyingglass","\r")
        menu.addItem(.separator())
        add("复制路径",#selector(copyItem),"doc.on.doc","c").keyEquivalentModifierMask = [.command,.option]
        add("复制名称",#selector(copyItem),"textformat").tag = 1
        if node != nil {
            menu.addItem(.separator())
            add("返回上一级",#selector(returnToParent),"arrow.up",String(UnicodeScalar(NSUpArrowFunctionKey)!))
        }
        return menu
    }
}
