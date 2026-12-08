import UIKit
import ImageIO

// MARK: - Typen

/// Auswahl für den Premium-Export der Mängelliste.
struct DefectExportOptions {
    /// Gewerke, die exportiert werden. `nil` = ganze Liste (alle Gewerke).
    var selectedTrades: Set<String>? = nil
    var onlyOpen = false
    /// Je Gewerk ein eigenes PDF (für den Versand an jede Firma einzeln).
    var separatePerTrade = false
}

/// Eine erzeugte PDF-Datei samt Mail-Vorbelegung.
struct DefectExportFile: Identifiable {
    let id = UUID()
    let tradeLabel: String
    let url: URL
    let recipients: [String]
    let subject: String
    let body: String
}

enum DefectExportError: LocalizedError {
    case premiumRequired
    case noDefects
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .premiumRequired: "Der Export der Mängelliste ist Teil von Baumio Pro."
        case .noDefects: "Keine Mängel vorhanden"
        case .renderFailed: "Das PDF konnte nicht erstellt werden."
        }
    }
}

// MARK: - Service

/// Erzeugt die Mängelliste als gruppiertes A4-PDF. Die Premium-Prüfung passiert hier selbst,
/// unabhängig davon, ob die Oberfläche den Button sperrt.
@MainActor
enum DefectListExportService {
    static let noTradeName = "Ohne Gewerk"
    private static let photoBucket = "defect-photos"
    private static let maxPhotoEdge = 1200

    static func isOpen(_ defect: DefectItem) -> Bool {
        defect.status.lowercased() != "behoben"
    }

    static func tradeName(of defect: DefectItem) -> String {
        let trimmed = defect.trade.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? noTradeName : trimmed
    }

    /// Mängel nach Auswahl filtern (Gewerke, nur offene).
    static func filter(_ defects: [DefectItem], options: DefectExportOptions) -> [DefectItem] {
        defects.filter { defect in
            if options.onlyOpen && !isOpen(defect) { return false }
            if let selected = options.selectedTrades, !selected.contains(tradeName(of: defect)) { return false }
            return true
        }
    }

    /// Gewerke mit Mängeln (leere Gewerke tauchen nicht auf), alphabetisch, „Ohne Gewerk“ zuletzt.
    static func tradeSummaries(_ defects: [DefectItem]) -> [(name: String, open: Int, total: Int)] {
        Dictionary(grouping: defects, by: tradeName(of:))
            .map { (name: $0.key, open: $0.value.filter(isOpen).count, total: $0.value.count) }
            .sorted(by: tradeOrder)
    }

    private static func tradeOrder(_ a: (name: String, open: Int, total: Int), _ b: (name: String, open: Int, total: Int)) -> Bool {
        if (a.name == noTradeName) != (b.name == noTradeName) { return b.name == noTradeName }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    /// Erzeugt ein oder mehrere PDFs im tmp-Verzeichnis.
    static func export(model: BaumioAppViewModel, options: DefectExportOptions, date: Date = Date()) async throws -> [DefectExportFile] {
        guard model.isPro else { throw DefectExportError.premiumRequired }

        let defects = filter(model.defects, options: options)
        guard !defects.isEmpty else { throw DefectExportError.noDefects }

        let projectName = model.selectedProject?.name ?? "Projekt"
        let groups = Dictionary(grouping: defects, by: tradeName(of:))
            .map { DefectPDFComposer.Group(name: $0.key, defects: sorted($0.value)) }
            .sorted { tradeOrder((name: $0.name, open: 0, total: 0), (name: $1.name, open: 0, total: 0)) }

        let photos = await loadPhotos(for: defects, model: model)
        let rooms = Dictionary(model.floorPlans.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })

        let fileDate = fileDateFormatter.string(from: date)
        let dateText = displayDateFormatter.string(from: date)
        let batches: [[DefectPDFComposer.Group]] = options.separatePerTrade ? groups.map { [$0] } : [groups]

        var files: [DefectExportFile] = []
        for batch in batches {
            let single = batch.count == 1 ? batch[0].name : nil
            let label = single ?? (options.selectedTrades == nil ? "Alle Gewerke" : "Auswahl")
            let fileTradePart = single ?? (options.selectedTrades == nil ? "Alle" : "Auswahl")
            let fileName = "Maengelliste_\(sanitize(projectName))_\(sanitize(fileTradePart))_\(fileDate).pdf"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

            let composer = DefectPDFComposer(
                projectName: projectName,
                dateText: dateText,
                scopeText: label,
                onlyOpen: options.onlyOpen,
                groups: batch,
                photos: photos,
                rooms: rooms
            )
            do { try composer.write(to: url) } catch { throw DefectExportError.renderFailed }

            files.append(DefectExportFile(
                tradeLabel: label,
                url: url,
                recipients: single.map { contactEmails(forTrade: $0, in: model.trades) } ?? [],
                subject: "Mängelliste – \(projectName) – \(label)",
                body: "Guten Tag,\n\nanbei die Mängelliste für „\(projectName)“ (\(label)) vom \(dateText).\n\nErstellt mit Baumio"
            ))
        }
        return files
    }

    // MARK: Hilfen

    /// Offene zuerst, dann nach Frist.
    private static func sorted(_ defects: [DefectItem]) -> [DefectItem] {
        defects.sorted {
            if isOpen($0) != isOpen($1) { return isOpen($0) }
            return $0.deadline < $1.deadline
        }
    }

    /// E-Mail-Adresse der Firma, deren Gewerk (Typ), Name oder Firmenname zum Gewerk des Mangels passt.
    private static func contactEmails(forTrade name: String, in trades: [Trade]) -> [String] {
        guard name != noTradeName else { return [] }
        let match = trades.first { trade in
            let email = trade.email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !email.isEmpty else { return false }
            return [trade.tradeType, trade.name, trade.company].contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        return match.map { [$0.email.trimmingCharacters(in: .whitespacesAndNewlines)] } ?? []
    }

    /// Dateinamen-sicher: Buchstaben (inkl. Umlaute) und Ziffern bleiben, alles andere wird „_“.
    private static func sanitize(_ text: String) -> String {
        let cleaned = String(text.map { $0.isLetter || $0.isNumber ? $0 : "_" })
        let collapsed = cleaned.split(separator: "_", omittingEmptySubsequences: true).joined(separator: "_")
        return collapsed.isEmpty ? "Projekt" : collapsed
    }

    private static let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let displayDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM.yyyy"
        return f
    }()

    /// Lädt je Mangel das erste Foto und verkleinert es auf max. 1200 px Kantenlänge.
    /// Es werden nur JPEG-Daten gehalten (kein dekodiertes Bitmap), um den Speicher zu schonen.
    private static func loadPhotos(for defects: [DefectItem], model: BaumioAppViewModel) async -> [UUID: Data] {
        var result: [UUID: Data] = [:]
        for defect in defects {
            guard let ref = model.defectPhotos[defect.id]?.first,
                  let url = try? await model.photoURL(bucket: photoBucket, path: ref.storagePath),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let scaled = downsampledJPEG(from: data, maxEdge: maxPhotoEdge) else { continue }
            result[defect.id] = scaled
        }
        return result
    }

    private static func downsampledJPEG(from data: Data, maxEdge: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        // Kleine Bilder unverändert übernehmen (kein Hochskalieren).
        if max(width, height) > 0, max(width, height) <= maxEdge, UIImage(data: data) != nil { return data }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.75)
    }
}

// MARK: - PDF-Layout

/// Zeichnet die Mängelliste auf A4-Seiten (595 × 842 pt). Zwei Durchläufe:
/// erst zählen (Seitenzahl für „Seite x von y“), dann zeichnen.
@MainActor
private final class DefectPDFComposer {
    struct Group {
        let name: String
        let defects: [DefectItem]
    }

    private let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
    private let margin: CGFloat = 40
    private let contentTop: CGFloat = 84
    private let contentBottom: CGFloat = 842 - 52
    private var contentWidth: CGFloat { pageRect.width - 2 * margin }

    private let projectName: String
    private let dateText: String
    private let scopeText: String
    private let onlyOpen: Bool
    private let groups: [Group]
    private let photos: [UUID: Data]
    private let rooms: [UUID: String]

    private var isDrawing = false
    private var page = 0
    private var totalPages = 0
    private var y: CGFloat = 0

    private static let accent = UIColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1)
    private static let gray = UIColor(white: 0.38, alpha: 1)
    private static let lightGray = UIColor(white: 0.85, alpha: 1)
    private static let cardFill = UIColor(white: 0.965, alpha: 1)
    private static let maxDescriptionLength = 1200

    init(projectName: String, dateText: String, scopeText: String, onlyOpen: Bool, groups: [Group], photos: [UUID: Data], rooms: [UUID: String]) {
        self.projectName = projectName
        self.dateText = dateText
        self.scopeText = scopeText
        self.onlyOpen = onlyOpen
        self.groups = groups
        self.photos = photos
        self.rooms = rooms
    }

    func write(to url: URL) throws {
        isDrawing = false
        layoutAll(context: nil)
        totalPages = page

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "Mängelliste – \(projectName)",
            kCGPDFContextCreator as String: "Baumio"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)
        isDrawing = true
        try renderer.writePDF(to: url) { context in
            layoutAll(context: context)
        }
    }

    // MARK: Ablauf

    private func layoutAll(context: UIGraphicsPDFRendererContext?) {
        page = 0
        beginPage(context)

        // Titelblock auf der ersten Seite
        let total = groups.reduce(0) { $0 + $1.defects.count }
        let open = groups.reduce(0) { $0 + $1.defects.filter(DefectListExportService.isOpen).count }
        y += drawText("Mängelliste", font: .boldSystemFont(ofSize: 20), color: .black, x: margin, width: contentWidth)
        let summary = "\(scopeText) · \(total) \(total == 1 ? "Mangel" : "Mängel") · \(open) offen" + (onlyOpen ? " (nur offene Mängel)" : "")
        y += drawText(summary, font: .systemFont(ofSize: 10), color: Self.gray, x: margin, width: contentWidth) + 14

        for group in groups {
            guard let first = group.defects.first else { continue }
            let headingHeight = groupHeadingHeight()
            // Überschrift nie allein am Seitenende: sie braucht mindestens den ersten Mangel.
            if y + headingHeight + defectHeight(first) > contentBottom, y > contentTop {
                beginPage(context)
            }
            drawGroupHeading(group)
            y += headingHeight

            for defect in group.defects {
                let height = defectHeight(defect)
                if y + height > contentBottom, y > contentTop { beginPage(context) }
                drawDefect(defect, top: y, height: height)
                y += height + 8
            }
            y += 8
        }
    }

    private func beginPage(_ context: UIGraphicsPDFRendererContext?) {
        page += 1
        y = contentTop
        guard isDrawing, let context else { return }
        context.beginPage()
        drawChrome()
    }

    // MARK: Kopf- und Fußzeile

    private func drawChrome() {
        _ = drawText(projectName, font: .boldSystemFont(ofSize: 12), color: .black, x: margin, width: contentWidth * 0.65, at: 34)
        _ = drawText("Erstellt mit Baumio", font: .systemFont(ofSize: 9), color: Self.gray, x: margin, width: contentWidth * 0.65, at: 50)
        _ = drawText(dateText, font: .systemFont(ofSize: 10), color: Self.gray, x: margin, width: contentWidth, at: 36, alignment: .right)
        strokeLine(at: 68, color: Self.accent, width: 1.5)

        strokeLine(at: pageRect.height - 42, color: Self.lightGray, width: 0.5)
        _ = drawText("Mängelliste – \(projectName)", font: .systemFont(ofSize: 8), color: Self.gray, x: margin, width: contentWidth * 0.7, at: pageRect.height - 34)
        _ = drawText("Seite \(page) von \(totalPages)", font: .systemFont(ofSize: 8), color: Self.gray, x: margin, width: contentWidth, at: pageRect.height - 34, alignment: .right)
    }

    // MARK: Gewerk-Überschrift

    private func groupHeadingHeight() -> CGFloat { 30 }

    private func drawGroupHeading(_ group: Group) {
        guard isDrawing else { return }
        let open = group.defects.filter(DefectListExportService.isOpen).count
        let countText = open == 1 ? "1 offener Mangel" : "\(open) offene Mängel"
        _ = drawText(group.name, font: .boldSystemFont(ofSize: 14), color: .black, x: margin, width: contentWidth * 0.65, at: y + 2)
        _ = drawText(countText, font: .systemFont(ofSize: 10), color: Self.gray, x: margin, width: contentWidth, at: y + 5, alignment: .right)
        strokeLine(at: y + 24, color: Self.lightGray, width: 0.75)
    }

    // MARK: Mangel

    private struct DefectLayout {
        let title: String
        let meta: String
        let location: String
        let description: String
        let photo: UIImage?
        let photoSize: CGSize
        let textWidth: CGFloat
    }

    private let padding: CGFloat = 8
    private let photoMaxSize = CGSize(width: 160, height: 120)

    private func makeLayout(_ defect: DefectItem) -> DefectLayout {
        var meta = ["Status: \(defect.status)", "Frist: \(DefectListExportService.displayDateFormatter.string(from: defect.deadline))"]
        if let created = defect.createdAt {
            meta.append("Erstellt: \(DefectListExportService.displayDateFormatter.string(from: created))")
        }

        var location = ["Raum/Bereich: \(defect.floorPlanID.flatMap { rooms[$0] }.flatMap { $0.isEmpty ? nil : $0 } ?? "–")"]
        let responsible = defect.responsible.trimmingCharacters(in: .whitespacesAndNewlines)
        if !responsible.isEmpty { location.append("Verantwortlich: \(responsible)") }

        // Die Beschreibung beginnt mit der Titelzeile – nicht doppelt ausgeben.
        var description = defect.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = description.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces) == defect.title {
            description = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
        if description.count > Self.maxDescriptionLength {
            description = String(description.prefix(Self.maxDescriptionLength)) + " …"
        }

        var photo: UIImage?
        var photoSize = CGSize.zero
        if let data = photos[defect.id], let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
            let scale = min(photoMaxSize.width / image.size.width, photoMaxSize.height / image.size.height, 1)
            photo = image
            photoSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        }

        let textWidth = contentWidth - 2 * padding - 4 - (photo == nil ? 0 : photoMaxSize.width + 10)
        return DefectLayout(
            title: defect.title,
            meta: meta.joined(separator: "   "),
            location: location.joined(separator: "   "),
            description: description,
            photo: photo,
            photoSize: photoSize,
            textWidth: textWidth
        )
    }

    private func textHeight(of layout: DefectLayout) -> CGFloat {
        var h = measure(layout.title, font: .boldSystemFont(ofSize: 11.5), width: layout.textWidth) + 3
        h += measure(layout.meta, font: .systemFont(ofSize: 9), width: layout.textWidth) + 2
        h += measure(layout.location, font: .systemFont(ofSize: 9), width: layout.textWidth)
        if !layout.description.isEmpty {
            h += 5 + measure(layout.description, font: .systemFont(ofSize: 10), width: layout.textWidth)
        }
        return h
    }

    private func defectHeight(_ defect: DefectItem) -> CGFloat {
        let layout = makeLayout(defect)
        let photoHeight = layout.photo == nil ? 0 : layout.photoSize.height
        // Mehr als eine Seite ist nicht umbrechbar – Beschreibung ist daher gekürzt.
        return min(max(textHeight(of: layout), photoHeight) + 2 * padding, contentBottom - contentTop)
    }

    private func drawDefect(_ defect: DefectItem, top: CGFloat, height: CGFloat) {
        guard isDrawing else { return }
        let layout = makeLayout(defect)
        let card = CGRect(x: margin, y: top, width: contentWidth, height: height)

        Self.cardFill.setFill()
        UIBezierPath(roundedRect: card, cornerRadius: 4).fill()
        statusColor(defect.status).setFill()
        UIBezierPath(roundedRect: CGRect(x: card.minX, y: card.minY, width: 3, height: card.height), cornerRadius: 1.5).fill()

        let x = margin + padding + 4
        var cursor = top + padding
        cursor += drawText(layout.title, font: .boldSystemFont(ofSize: 11.5), color: .black, x: x, width: layout.textWidth, at: cursor) + 3
        cursor += drawText(layout.meta, font: .systemFont(ofSize: 9), color: statusColor(defect.status), x: x, width: layout.textWidth, at: cursor) + 2
        cursor += drawText(layout.location, font: .systemFont(ofSize: 9), color: Self.gray, x: x, width: layout.textWidth, at: cursor)
        if !layout.description.isEmpty {
            _ = drawText(layout.description, font: .systemFont(ofSize: 10), color: UIColor(white: 0.15, alpha: 1), x: x, width: layout.textWidth, at: cursor + 5)
        }

        if let photo = layout.photo {
            let photoRect = CGRect(
                x: card.maxX - padding - layout.photoSize.width,
                y: top + padding,
                width: layout.photoSize.width,
                height: layout.photoSize.height
            )
            photo.draw(in: photoRect)
        }
    }

    private func statusColor(_ status: String) -> UIColor {
        switch status.lowercased() {
        case "behoben": UIColor(red: 0.13, green: 0.65, blue: 0.32, alpha: 1)
        case "in bearbeitung": UIColor(red: 0.15, green: 0.39, blue: 0.85, alpha: 1)
        default: UIColor(red: 0.80, green: 0.45, blue: 0.02, alpha: 1)
        }
    }

    // MARK: Zeichenhilfen

    private func measure(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return ceil(rect.height)
    }

    /// Zeichnet Text (nur im Zeichen-Durchlauf) und liefert die belegte Höhe.
    /// Ohne `at` wird bei `y` gezeichnet.
    @discardableResult
    private func drawText(_ text: String, font: UIFont, color: UIColor, x: CGFloat, width: CGFloat, at top: CGFloat? = nil, alignment: NSTextAlignment = .left) -> CGFloat {
        let height = measure(text, font: font, width: width)
        guard isDrawing, height > 0 else { return height }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping
        (text as NSString).draw(
            with: CGRect(x: x, y: top ?? y, width: width, height: height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style],
            context: nil
        )
        return height
    }

    private func strokeLine(at top: CGFloat, color: UIColor, width: CGFloat) {
        guard isDrawing else { return }
        let path = UIBezierPath()
        path.move(to: CGPoint(x: margin, y: top))
        path.addLine(to: CGPoint(x: pageRect.width - margin, y: top))
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }
}
