import Foundation
import ImageIO
import CoreGraphics

/// A job as one self-contained HTML file, for a client or a teammate to open: the job's name, the
/// date, the counts and the sign-off, then each inspected screen with its snags marked and listed
/// (open, fixed and dismissed apart). Every picture is embedded as a downscaled JPEG. No scripts, no
/// remote resources, nothing outside the file. Works in light and dark, and prints.
public enum JobReport {
    /// A screenshot made small enough to embed.
    public struct Picture: Equatable, Sendable {
        public var jpeg: Data
        public var width: Int
        public var height: Int

        public init(jpeg: Data, width: Int, height: Int) {
            self.jpeg = jpeg; self.width = width; self.height = height
        }
    }

    /// The longest side of an embedded screenshot, in pixels.
    public static let maxPixels = 1600
    /// The tallest a screenshot is shown, in CSS pixels, so a long phone screen doesn't fill a page.
    static let maxShownHeight = 860.0

    // MARK: The file

    /// The report for `job`, as at `date`. `picture` makes each screenshot's embedded copy (nil when it
    /// can't be read: the screen is listed without it).
    public static func html(for job: Job, at date: Date = Date(), timeZone: TimeZone = .current,
                            picture: (String) -> Picture? = { JobReport.picture(at: $0) }) -> String {
        let round = job.round
        let screens = round.rooms.filter { $0.state == .done }
        let notInspected = round.rooms.count - screens.count
        let snags = screens.flatMap(\.snags)
        let open = snags.filter { $0.status == .open }.count
        let fixed = snags.filter { $0.status == .fixed }.count
        let dismissed = snags.filter { $0.status == .notASnag }.count
        let owners = snags.filter(\.raisedByOwner).count
        let name = escape(job.displayName)

        var body: [String] = []
        body.append("<header>")
        body.append("<p class=\"kicker\">Snag report</p>")
        body.append("<h1>\(name)</h1>")
        body.append("<p class=\"muted\">Made \(escape(SignOff.day(date, timeZone: timeZone)))</p>")
        body.append("<ul class=\"counts\">")
        body.append("<li><b>\(screens.count)</b> \(plural(screens.count, "screen")) inspected</li>")
        body.append("<li class=\"open\"><b>\(open)</b> open</li>")
        body.append("<li class=\"fixed\"><b>\(fixed)</b> fixed</li>")
        body.append("<li class=\"dismissed\"><b>\(dismissed)</b> dismissed</li>")
        body.append("</ul>")
        body.append("<p class=\"signoff\">\(escape(signOffLine(round, open: open, timeZone: timeZone)))</p>")
        var notes: [String] = []
        if owners > 0 { notes.append("\(owners) \(plural(owners, "snag")) \(owners == 1 ? "was" : "were") raised by the owner, not the inspector.") }
        if notInspected > 0 { notes.append("\(notInspected) \(plural(notInspected, "screen")) not inspected yet \(notInspected == 1 ? "is" : "are") left out.") }
        if !notes.isEmpty { body.append("<p class=\"muted\">\(escape(notes.joined(separator: " ")))</p>") }
        body.append("</header>")

        if screens.isEmpty {
            body.append("<p class=\"muted\">No screens inspected yet.</p>")
        }
        for room in screens {
            body += section(for: room, picture: picture(room.imagePath))
        }
        body.append("<footer class=\"muted\">Made with Snag.</footer>")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <meta name="color-scheme" content="light dark">
        <title>\(name): snag report</title>
        <style>
        \(style)
        </style>
        </head>
        <body>
        <main>
        \(body.joined(separator: "\n"))
        </main>
        </body>
        </html>

        """
    }

    /// What the report says about signing off.
    static func signOffLine(_ round: WalkRound, open: Int, timeZone: TimeZone) -> String {
        if let signOff = round.standingSignOff {
            let counts = signOff.countsLine.map { ", with \($0)" } ?? ""
            return signOff.line(timeZone: timeZone) + counts + "."
        }
        if open > 0 { return "Not signed off: \(open) \(plural(open, "snag")) still open." }
        return "Not signed off yet."
    }

    /// One screen: its name, the screenshot with every snag marked by its number, and the lists.
    static func section(for room: Room, picture: Picture?) -> [String] {
        let open = room.snags.filter { $0.status == .open }
        let fixed = room.snags.filter { $0.status == .fixed }
        let dismissed = room.snags.filter { $0.status == .notASnag }
        // Each keeps its number on the screen (`Room.number(of:)`), as in the app and the copied list.
        let ordered = open + fixed + dismissed
        let number = Dictionary(ordered.map { ($0.id, room.number(of: $0.id) ?? 0) }, uniquingKeysWith: { first, _ in first })

        var lines = ["<section class=\"screen\">", "<h2>\(escape(JobSheet.oneLine(room.screen ?? room.label)))</h2>"]
        if let context = context(for: room) { lines.append("<p class=\"muted\">\(escape(context))</p>") }
        if let picture {
            let aspect = Double(picture.width) / Double(max(picture.height, 1))
            let width = Int(min(Double(picture.width), maxShownHeight * aspect).rounded())
            lines.append("<div class=\"shot\" style=\"width: min(100%, \(width)px)\">")
            lines.append("<img alt=\"\(escape(JobSheet.oneLine(room.screen ?? room.label)))\" src=\"data:image/jpeg;base64,\(picture.jpeg.base64EncodedString())\">")
            for snag in ordered.reversed() {
                lines.append(mark(for: snag, number: number[snag.id] ?? 0))
            }
            lines.append("</div>")
        } else {
            lines.append("<p class=\"missing\">The screenshot isn't available.</p>")
        }
        if ordered.isEmpty {
            lines.append("<p class=\"clean\">No snags on this screen.</p>")
        }
        for (title, kind, list) in [("Open", "open", open), ("Fixed", "fixed", fixed), ("Dismissed as not a snag", "dismissed", dismissed)] where !list.isEmpty {
            lines.append("<h3 class=\"\(kind)\">\(title)</h3>")
            lines.append("<ol class=\"snags \(kind)\">")
            for snag in list { lines.append(item(for: snag, number: number[snag.id] ?? 0)) }
            lines.append("</ol>")
        }
        lines.append("</section>")
        return lines
    }

    static func kind(_ snag: Snag) -> String {
        switch snag.status {
        case .open: return "open"
        case .fixed: return "fixed"
        case .notASnag: return "dismissed"
        }
    }

    /// The box on the screenshot, numbered. A snag about the whole screen gets only its number.
    static func mark(for snag: Snag, number: Int) -> String {
        let box = snag.box.clamped
        if snag.box.isWhole {
            return "<span class=\"mark whole \(kind(snag))\"><b>\(number)</b></span>"
        }
        func pct(_ v: Double) -> String { String(format: "%.2f%%", v * 100) }
        // The owner pointed at a place rather than drew a box: their mark sits on that point.
        if snag.raisedByOwner {
            let centre = box.centre
            return "<span class=\"mark point \(kind(snag))\" style=\"left: \(pct(centre.x)); top: \(pct(centre.y))\"><b>\(number)</b></span>"
        }
        return "<span class=\"mark \(kind(snag))\" style=\"left: \(pct(box.x)); top: \(pct(box.y)); width: \(pct(box.w)); height: \(pct(box.h))\"><b>\(number)</b></span>"
    }

    static func item(for snag: Snag, number: Int) -> String {
        var tags = ["<span class=\"tag \(snag.severity.rawValue)\">\(snag.severity.rawValue)</span>"]
        if snag.raisedByOwner { tags.append("<span class=\"tag owner\">\(escape(OwnerSnag.mark))</span>") }
        if snag.isClaimed { tags.append("<span class=\"tag\">Reported fixed, not checked yet</span>") }
        if snag.isQueried { tags.append("<span class=\"tag\">Queried, waiting for the owner</span>") }
        let detail = JobSheet.oneLine(snag.detail)
        let where_ = snag.box.isWhole ? "The whole screen." : ""
        var text = "<li value=\"\(number)\"><p><b>\(escape(JobSheet.oneLine(snag.title)))</b> \(tags.joined(separator: " "))</p>"
        if !detail.isEmpty || !where_.isEmpty {
            text += "<p class=\"detail\">\(escape([detail, where_].filter { !$0.isEmpty }.joined(separator: " ")))</p>"
        }
        return text + "</li>"
    }

    /// The page address or device a screen came from, if Snag kept it.
    static func context(for room: Room) -> String? {
        if let web = room.web {
            return "\(JobSheet.oneLine(web.url)), \(web.size.rawValue), \(web.look.rawValue)"
        }
        if let device = room.simulator { return JobSheet.oneLine(device) }
        return nil
    }

    static func plural(_ count: Int, _ noun: String) -> String { count == 1 ? noun : noun + "s" }

    /// Text made safe to put in HTML, in an element or an attribute.
    public static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    // MARK: Pictures

    /// The screenshot at `path`, the right way up, no longer than `maxPixels` on its longest side, on
    /// white where it was transparent, as a JPEG. Nil when it can't be read.
    public static func picture(at path: String, maxPixels: Int = JobReport.maxPixels, quality: Double = 0.75) -> Picture? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let flat = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { return nil }
        return Picture(jpeg: data as Data, width: width, height: height)
    }

    // MARK: Saving

    /// "Bin Man snag report 2026-12-15.html"
    public static func fileName(for job: Job, at date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd"
        let name = job.displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(name) snag report \(format.string(from: date)).html"
    }

    /// Write the report to the file the owner picked, and nowhere else.
    public static func write(_ html: String, to file: URL) throws {
        try Data(html.utf8).write(to: file, options: .atomic)
    }

    // MARK: Look

    static let style = """
    :root { color-scheme: light dark; --bg: #faf9f6; --card: #ffffff; --fg: #1d1d1f; --muted: #6b6b70; --line: #e2e0da;
      --open: #c8361d; --fixed: #2c7a3a; --dismissed: #85858a; --owner: #6a4fb3; }
    @media (prefers-color-scheme: dark) {
      :root { --bg: #161618; --card: #1f1f22; --fg: #f1f1f2; --muted: #a2a2a8; --line: #34343a;
        --open: #ff6e50; --fixed: #63c873; --dismissed: #8f8f95; --owner: #b49cff; }
    }
    * { box-sizing: border-box; }
    body { margin: 0; background: var(--bg); color: var(--fg);
      font: 15px/1.5 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Helvetica, Arial, sans-serif; }
    main { max-width: 960px; margin: 0 auto; padding: 48px 24px 64px; }
    h1 { font-size: 32px; line-height: 1.15; margin: 4px 0 4px; letter-spacing: -0.01em; }
    h2 { font-size: 21px; margin: 0 0 4px; }
    h3 { font-size: 13px; text-transform: uppercase; letter-spacing: 0.06em; margin: 20px 0 6px; }
    p { margin: 0 0 8px; }
    .kicker { font-size: 13px; text-transform: uppercase; letter-spacing: 0.08em; color: var(--muted); margin: 0; }
    .muted { color: var(--muted); }
    header { padding-bottom: 24px; border-bottom: 1px solid var(--line); margin-bottom: 32px; }
    .counts { list-style: none; padding: 0; margin: 16px 0; display: flex; flex-wrap: wrap; gap: 8px 24px; }
    .counts b { font-size: 22px; margin-right: 4px; font-variant-numeric: tabular-nums; }
    .counts .open b, h3.open { color: var(--open); }
    .counts .fixed b, h3.fixed { color: var(--fixed); }
    .counts .dismissed b, h3.dismissed { color: var(--dismissed); }
    .signoff { font-weight: 600; }
    .screen { background: var(--card); border: 1px solid var(--line); border-radius: 12px; padding: 24px; margin: 0 0 32px; }
    .shot { position: relative; margin: 16px 0 8px; line-height: 0; }
    .shot img { display: block; width: 100%; height: auto; border: 1px solid var(--line); border-radius: 6px; }
    .mark { position: absolute; border: 2px solid var(--open); border-radius: 4px; line-height: 1; }
    .mark.fixed { border-color: var(--fixed); border-style: dashed; }
    .mark.dismissed { border-color: var(--dismissed); border-style: dotted; }
    .mark.whole { border: 0; left: 8px; top: 8px; }
    .mark.point { border: 0; width: 0; height: 0; }
    .mark.point b { left: 0; top: 0; box-shadow: 0 0 0 3px rgba(255, 255, 255, 0.85); }
    .mark b { position: absolute; left: -2px; top: -2px; transform: translate(-50%, -50%); min-width: 22px; height: 22px;
      padding: 0 5px; border-radius: 11px; background: var(--open); color: #fff; font-size: 12px; line-height: 22px; text-align: center; }
    .mark.whole b { position: static; display: inline-block; transform: none; }
    .mark.fixed b { background: var(--fixed); }
    .mark.dismissed b { background: var(--dismissed); }
    .snags { margin: 0; padding-left: 28px; }
    .snags li { margin: 0 0 10px; }
    .snags li::marker { font-weight: 700; font-variant-numeric: tabular-nums; }
    .snags.open li::marker { color: var(--open); }
    .snags.fixed li::marker { color: var(--fixed); }
    .snags.dismissed li::marker { color: var(--dismissed); }
    .snags.fixed b, .snags.dismissed b { font-weight: 600; }
    .detail { color: var(--muted); }
    .tag { display: inline-block; font-size: 11px; line-height: 18px; padding: 0 7px; border-radius: 9px; border: 1px solid var(--line);
      color: var(--muted); vertical-align: 1px; white-space: nowrap; }
    .tag.major { color: var(--open); border-color: var(--open); }
    .tag.owner { color: var(--owner); border-color: var(--owner); }
    .missing, .clean { color: var(--muted); font-style: italic; }
    footer { margin-top: 32px; font-size: 13px; }
    @media print {
      :root { --bg: #ffffff; --card: #ffffff; --fg: #000000; --muted: #555555; --line: #cccccc;
        --open: #c8361d; --fixed: #2c7a3a; --dismissed: #777777; --owner: #6a4fb3; }
      * { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
      main { max-width: none; padding: 0; }
      .screen { border: 0; padding: 0; break-inside: avoid-page; page-break-inside: avoid; }
      .shot { max-width: 70%; }
      h2, h3 { break-after: avoid; }
    }
    """
}
