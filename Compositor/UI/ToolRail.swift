import SwiftUI

/// How the tool rail lays out its tools: one column as it always has, or two for a rail about half as tall when one
/// doesn't fit.
enum ToolRailLayout {
    static let buttonSize: CGFloat = 36
    static let columnSpacing: CGFloat = 8
    static let rowSpacing: CGFloat = 10
    static let topPadding: CGFloat = 16
    static let bottomPadding: CGFloat = 12

    /// 56 pt in one column; 92 in two (two buttons, the gap between them and 6 pt margins each side).
    static func width(columns: Int) -> CGFloat {
        columns >= 2 ? buttonSize * 2 + columnSpacing + 12 : 56
    }

    /// How tall the rail's contents are: a row of buttons and a gap for each row of tools, then the color swatches.
    static func height(tools: Int, columns: Int) -> CGFloat {
        let rows = CGFloat(rows(Array(repeating: .move, count: tools), columns: columns).count)
        return topPadding + rows * (buttonSize + rowSpacing) + ColorPaletteControls.height + bottomPadding
    }

    /// The tools in rows of `columns`, in the rail's order read left to right.
    static func rows(_ tools: [NavigationTool], columns: Int) -> [[NavigationTool]] {
        let count = min(2, max(1, columns))
        return stride(from: 0, to: tools.count, by: count).map { Array(tools[$0..<min($0 + count, tools.count)]) }
    }
}

/// The tools down the left of the window, with the color swatches under them: in one column while it fits the
/// window's height, otherwise in two, which scroll if the window is shorter still.
struct ToolRail: View {
    @Bindable var session: EditorSession
    /// Whether one column fits. Worked out from the rail's height, not by `ViewThatFits`, which built both columns anew
    /// to measure them each time anything in the window changed: every step of a drag on the canvas.
    @State private var fitsOneColumn = true

    var body: some View {
        Group {
            if fitsOneColumn {
                ToolRailStack(session: session, columns: 1)
            } else {
                // Scrolls when the window is too short for every tool, rather than pushing the bars above and below away.
                IndicatorlessScrollView { ToolRailStack(session: session, columns: 2) }
                    .frame(width: ToolRailLayout.width(columns: 2))
            }
        }
        // No taller than it's offered, so a column that doesn't fit can't make room for itself.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: Bool.self) {
            $0.size.height >= ToolRailLayout.height(tools: ToolRailStack.tools.count, columns: 1)
        } action: { fitsOneColumn = $0 }
    }
}

/// The rail's contents: the tools in rows, and the color swatches.
struct ToolRailStack: View {
    @Bindable var session: EditorSession
    let columns: Int

    static let tools = NavigationTool.allCases.filter { $0 != .idle }

    var body: some View {
        let width = ToolRailLayout.width(columns: columns)
        let twoColumns = columns >= 2
        VStack(spacing: ToolRailLayout.rowSpacing) {
            ForEach(Array(ToolRailLayout.rows(Self.tools, columns: columns).enumerated()), id: \.offset) { _, row in
                HStack(spacing: ToolRailLayout.columnSpacing) {
                    ForEach(row, id: \.self) { toolButton($0) }
                }
                // A lone last tool stays in the left column.
                .frame(width: twoColumns ? ToolRailLayout.buttonSize * 2 + ToolRailLayout.columnSpacing : ToolRailLayout.buttonSize,
                       alignment: .leading)
            }
            ColorPaletteControls(session: session)
        }
        .padding(.top, ToolRailLayout.topPadding).padding(.bottom, ToolRailLayout.bottomPadding)
        .frame(width: width)
    }

    private func toolButton(_ tool: NavigationTool) -> some View {
        Button { session.selectTool(tool) } label: {
            Group {
                if tool == .gradient { GradientToolIcon().frame(width: 18, height: 18) }
                else if tool == .cloneStamp { CloneStampToolIcon().frame(width: 18, height: 18) }
                else if tool == .lasso, session.lassoKind == .polygonal { PolygonalLassoToolIcon().frame(width: 18, height: 18) }
                else if tool == .wand, session.wandMode == .object { ObjectSelectionToolIcon().frame(width: 18, height: 18) }
                // The Marquee's icon follows its shape: a dashed circle in Ellipse mode.
                else {
                    Image(systemName: tool == .marquee && session.marqueeKind == .ellipse ? "circle.dashed" : session.symbol(for: tool))
                        .font(.system(size: 17))
                        // The hand turned so its thumb is on the left, as a left hand grabbing the canvas.
                        .scaleEffect(x: tool == .hand ? -1 : 1, y: 1)
                }
            }
            .frame(width: ToolRailLayout.buttonSize, height: ToolRailLayout.buttonSize)
            .background(session.tool == tool ? CompositorAppearance.ink.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(session.tool == tool ? CompositorAppearance.ink.opacity(0.14) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(tool.label).accessibilityLabel(tool.label)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(session.tool == tool ? .isSelected : [])
    }
}
