import AppKit

/// The bar above a document that something is wrong with. It only says what was clicked.
final class ConflictBar: NSView {
    enum Question: Equatable {
        case conflict, deleted
        case unreadable(String)
        case needsUTF8(String)
        case slowPreview

        /// Nil when there is nothing to ask or to say.
        init?(_ status: DocumentController.Status) {
            switch status {
            case .clean, .changed: return nil
            case .conflict: self = .conflict
            case .deleted: self = .deleted
            case .unreadable(let reason): self = .unreadable(reason)
            }
        }

        fileprivate var message: String {
            switch self {
            case .conflict: "Another program changed this file."
            case .deleted: "This file was deleted. Saving creates it again."
            case .unreadable(let reason): "This file can’t be read. \(reason)"
            case .needsUTF8(let reason): reason
            case .slowPreview: "Preview took too long, so this is the plain text."
            }
        }

        fileprivate var answers: [Answer] {
            switch self {
            case .conflict: [.keepMine, .reload]
            case .deleted: []
            case .unreadable: [.tryAgain]
            case .needsUTF8: [.saveAsUTF8]
            case .slowPreview: [.showPreview]
            }
        }
    }

    enum Answer: String {
        case keepMine = "Keep Mine", reload = "Reload", tryAgain = "Try Again", saveAsUTF8 = "Save As UTF-8"
        case showPreview = "Show Preview"
    }

    private let onAnswer: (Answer) -> Void
    private let row: NSStackView
    /// As beside the text.
    var margin: CGFloat = 12 { didSet { (row.edgeInsets.left, row.edgeInsets.right) = (margin, margin) } }

    init(_ question: Question, onAnswer: @escaping (Answer) -> Void) {
        self.onAnswer = onAnswer
        row = NSStackView()
        super.init(frame: .zero)

        let message = NSTextField(wrappingLabelWithString: question.message)
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = question.answers.map { answer in
            let button = NSButton(title: answer.rawValue, target: self, action: #selector(clicked))
            button.identifier = NSUserInterfaceItemIdentifier(answer.rawValue)
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            return button
        }
        row.setViews([message] + buttons, in: .leading)
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 6, left: margin, bottom: 6, right: margin)
        let line = NSBox()
        line.boxType = .separator
        for view in [row, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            view.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("made in code only")
    }

    @objc private func clicked(_ button: NSButton) {
        if let answer = (button.identifier?.rawValue).flatMap(Answer.init) { onAnswer(answer) }
    }
}
