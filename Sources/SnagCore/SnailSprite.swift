import Foundation

/// What he's doing, which decides how he moves.
public enum SnailMood: String, CaseIterable, Sendable {
    /// Waiting. Blinks, and now and then glances back along his shell.
    case idle
    /// Going somewhere: the shell rides up and down as his foot stretches.
    case walking
    /// Inspecting: clipboard up, eyes down on it, pencil going.
    case looking
    /// Found something: clipboard up and an exclamation mark over his shell.
    case found
    /// Nothing wrong, or signed off: a tick over his shell, eyes shut, a little bounce.
    case pleased
    /// Nothing's happened for a while, or he's been told to stop: eyes shut, breathing slow.
    case dozing
    /// Poked: ducks under his hat.
    case hiding
}

/// The inspector as a grid of characters, one per pixel, for any mood at any moment. He is drawn in
/// stepped frames like an old game sprite. The app and the site both draw from this grid (the
/// site's copy is site/src/snail.ts; keep the two in step).
public enum SnailSprite {
    public static let columns = 22
    public static let rows = 14
    /// How many times a second he steps.
    public static let framesPerSecond = 8
    /// The frame to show when he can't move (Reduce Motion, a drawing to an image).
    public static let stillTick = 12

    static let base: [String] = [
        "..............WWWW....",
        ".............WWWWWW...",
        "............wwwwwwww..",
        ".....SSSSS....BBBB....",
        "...SSSSSSSSS..BKBK....",
        "..SSSssssSSSS.BBBB....",
        ".SSSsSSSSsSSS.BBBB....",
        ".SSsSSssSSsSS.BBB..CCC",
        ".SSsSsSSsSsSSBBBB.cCCC",
        ".SSsSSssSSsSSBBBB..CRC",
        ".SSSsSSSSsSSBBBBB..CCC",
        "..SSSssssSSBBBBBB.....",
        "bBBBBBBBBBBBBBBBb.....",
        ".bbbbbbbbbbbbbbb......",
    ]

    /// Every character a frame may hold. `.` is empty; the rest are colours:
    /// S shell, s shell line, B body, b body shade, W hat, w hat brim, K eye, C clipboard paper,
    /// c clipboard clip, R red (the snag on his clipboard, an exclamation mark), G green (a tick),
    /// Z chalk (a snore).
    public static let characters: Set<Character> = [".", "S", "s", "B", "b", "W", "w", "K", "C", "c", "R", "G", "Z"]

    /// The grid for a mood, `tick` steps after the mood began.
    public static func frame(_ mood: SnailMood, tick: Int) -> [String] {
        var grid = base.map { Array($0) }
        let tick = max(0, tick)
        switch mood {
        case .idle:
            if tick % 34 == 33 { eyes(&grid, .shut) }
            else if (20..<26).contains(tick % 61) { eyes(&grid, .back) }
        case .walking:
            if (tick / 3) % 2 == 1 {
                liftShell(&grid)
                stretchFoot(&grid)
            }
        case .looking:
            raiseClipboard(&grid)
            // The pencil mark moves as he writes.
            if (tick / 2) % 2 == 1 { grid[8][20] = "C"; grid[7][20] = "R" }
            eyes(&grid, tick % 40 == 39 ? .shut : .down)
        case .found:
            raiseClipboard(&grid)
            // Flashes twice, then stays.
            if tick >= 8 || (tick / 2) % 2 == 0 {
                for row in 0...2 { grid[row][1] = "R" }
                grid[4][1] = "R"
            }
        case .pleased:
            eyes(&grid, .shut)
            // A tick over his shell, and the mark on his clipboard ticked off too.
            for (row, column) in [(2, 0), (3, 1), (2, 2), (1, 3), (0, 4)] { grid[row][column] = "G" }
            grid[9][20] = "G"
            if tick < 12, (tick / 2) % 2 == 1 { liftShell(&grid) }
        case .dozing:
            eyes(&grid, .shut)
            if (tick / 8) % 2 == 1 { liftShell(&grid) }
            switch (tick / 5) % 4 {
            case 1: grid[2][10] = "Z"
            case 2: grid[2][10] = "Z"; grid[1][9] = "Z"
            case 3: grid[1][9] = "Z"; grid[0][8] = "Z"
            default: break
            }
        case .hiding:
            if tick < 1 { eyes(&grid, .shut) } else { duck(&grid) }
        }
        return grid.map { String($0) }
    }

    /// Whether the frame at `tick` differs from the one before it, so a view need only redraw then.
    /// The first frame of a mood always counts as a change.
    public static func changes(_ mood: SnailMood, at tick: Int) -> Bool {
        guard tick > 0 else { return true }
        return frame(mood, tick: tick) != frame(mood, tick: tick - 1)
    }

    /// The next tick after `tick` on which the frame changes, or nil if it holds still from here on
    /// (looked for up to `horizon` ticks ahead).
    public static func nextChange(_ mood: SnailMood, after tick: Int, horizon: Int = 512) -> Int? {
        let start = max(0, tick)
        var previous = frame(mood, tick: start)
        for next in (start + 1)...(start + horizon) {
            let current = frame(mood, tick: next)
            if current != previous { return next }
            previous = current
        }
        return nil
    }

    private enum Eyes { case shut, back, down }

    private static func eyes(_ grid: inout [[Character]], _ eyes: Eyes) {
        grid[4][15] = "B"; grid[4][17] = "B"
        switch eyes {
        case .shut: grid[4][15] = "b"; grid[4][17] = "b"
        case .back: grid[4][14] = "K"; grid[4][16] = "K"
        case .down: grid[5][15] = "K"; grid[5][17] = "K"
        }
    }

    /// The shell rides up a pixel, showing the body under it.
    private static func liftShell(_ grid: inout [[Character]]) {
        for row in 1..<rows - 2 {
            for column in 0..<13 where "Ss".contains(grid[row + 1][column]) {
                grid[row][column] = grid[row + 1][column]
                // The lowest shell pixel in a column leaves body behind it, or nothing at the shell's rim.
                if !"Ss".contains(grid[row + 2][column]) { grid[row + 1][column] = grid[row + 2][column] == "." ? "." : "B" }
            }
        }
    }

    /// His foot reaches forward a pixel.
    private static func stretchFoot(_ grid: inout [[Character]]) {
        for row in [12, 13] {
            grid[row] = ["."] + grid[row].dropLast()
        }
    }

    private static func raiseClipboard(_ grid: inout [[Character]]) {
        for row in 6...9 {
            for column in 18..<columns { grid[row][column] = grid[row + 1][column] }
        }
        for column in 18..<columns { grid[10][column] = "." }
    }

    /// Head in, hat down on his shoulders.
    private static func duck(_ grid: inout [[Character]]) {
        let hat = (0...2).map { grid[$0] }
        for row in 0...6 {
            for column in (row < 3 ? 12 : 13)..<columns { grid[row][column] = "." }
        }
        // The hat drops four rows and slips a pixel forward, clear of the shell.
        for (offset, line) in hat.enumerated() {
            for column in 12..<columns - 1 where line[column] != "." { grid[4 + offset][column + 1] = line[column] }
        }
    }
}
