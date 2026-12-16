import AppKit

final class AudioSourcePicker: NSPopUpButton, NSMenuDelegate {
    var onSelect: ((AudioPanelAction) -> Void)?
    private var source = AudioSource.system
    private var microphoneUID: String?

    init() {
        super.init(frame: NSRect(x: 114, y: 74, width: 132, height: 32), pullsDown: true)
        isBordered = false
        font = .systemFont(ofSize: 13, weight: .medium)
        alignment = .left
        setAccessibilityLabel("Recording source")
        toolTip = "Choose what to record"
        addItem(withTitle: "")
        menu?.delegate = self
    }

    required init?(coder _: NSCoder) {
        nil
    }

    func update(source: AudioSource, microphoneUID: String?) {
        self.source = source
        self.microphoneUID = microphoneUID
        item(at: 0)?.title = source.title
        item(at: 0)?.image = NSImage(systemSymbolName: source.symbol, accessibilityDescription: nil)
        synchronizeTitleAndSelectedItem()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        while menu.items.count > 1 {
            menu.removeItem(at: 1)
        }
        for mode in AudioSource.allCases {
            let item = addChoice(mode.title, source: mode, uid: microphoneUID, checked: mode == source)
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
        }
        guard source.includesMicrophone else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Microphone Input"))
        addChoice("System Default", source: source, uid: nil, checked: microphoneUID == nil)
        for device in AudioSource.microphones() {
            addChoice(device.name, source: source, uid: device.uid, checked: microphoneUID == device.uid)
        }
    }

    @discardableResult
    private func addChoice(_ title: String, source: AudioSource, uid: String?, checked: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.state = checked ? .on : .off
        item.representedObject = AudioPanelAction.source(source, microphoneUID: uid)
        menu?.addItem(item)
        return item
    }

    @objc private func choose(_ item: NSMenuItem) {
        if let selection = item.representedObject as? AudioPanelAction {
            onSelect?(selection)
        }
    }
}
