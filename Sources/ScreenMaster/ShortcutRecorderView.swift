import AppKit
import Carbon

/// A button-like control that records a key combination when clicked.
final class ShortcutRecorderView: NSButton {

    /// Called with the recorded Carbon (keyCode, modifiers) when capture succeeds.
    var onRecord: ((UInt32, UInt32) -> Void)?

    private var isRecording = false {
        didSet { refreshTitle() }
    }

    private var keyCode: UInt32
    private var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
        refreshTitle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggleRecording() {
        isRecording.toggle()
        if isRecording {
            window?.makeFirstResponder(self)
        }
    }

    private func refreshTitle() {
        if isRecording {
            title = "Type shortcut…"
        } else {
            title = KeyCodes.describe(keyCode: keyCode, modifiers: modifiers)
        }
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }

        // Allow Esc to cancel recording.
        if event.keyCode == 53 {
            isRecording = false
            return
        }

        let mods = KeyCodes.carbonModifiers(from: event.modifierFlags)
        guard KeyCodes.hasModifier(mods) else {
            NSSound.beep() // require at least one modifier
            return
        }

        keyCode = UInt32(event.keyCode)
        modifiers = mods
        isRecording = false
        onRecord?(keyCode, modifiers)
    }

    override func flagsChanged(with event: NSEvent) {
        // Ignore lone modifier presses while recording.
        super.flagsChanged(with: event)
    }
}
