import CleanCoreKit
import CleanUI
import SwiftUI

// The two alternative navigation styles (Settings > General > Navigation): section tabs on top
// and a floating dock. The sidebar lives in Navigation.swift.

// MARK: - Shared

/// Remembers the last module opened in each section, so a section tab returns to it.
@MainActor
private final class SectionMemory {
    static let shared = SectionMemory()
    var last: [NavSection: SidebarItem] = [:]

    func target(for section: NavSection) -> SidebarItem {
        last[section] ?? section.items[0]
    }

    func note(_ item: SidebarItem) {
        if let section = item.navSection { last[section] = item }
    }
}

/// Round icon button for History, Settings and Screen Cleaning.
private struct UtilityButton: View {
    let item: SidebarItem
    let isActive: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: item.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isActive ? Palette.onAccent : Palette.textSecondary)
                .frame(width: 34, height: 34)
                .background(isActive ? Palette.accentFill : hovering ? Palette.surfaceRaised : Palette.surfaceCard, in: Circle())
                .overlay(Circle().strokeBorder(isActive ? .clear : Palette.cardEdge))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(item.title)
        .accessibilityLabel(item.title)
    }
}

// MARK: - Tabs on top

/// Section pills in the title bar row, the section's modules as chips under them.
struct TopTabsBar: View {
    @Environment(AppModel.self) private var model
    @Namespace private var tabs
    @Namespace private var chips

    private var current: NavSection? { model.selection.navSection }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Traffic lights sit here: the window has no title bar.
                Color.clear.frame(width: 64, height: 1)
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    ForEach(NavSection.allCases) { section in
                        tab(section)
                    }
                }
                .padding(4)
                .background(Palette.surfaceCard.opacity(0.75), in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.cardEdge))
                .shadow(color: Palette.cardShadow, radius: 8, y: 2)
                Spacer(minLength: 0)
                ForEach(NavSection.utilities) { item in
                    UtilityButton(item: item, isActive: model.selection == item) { model.selection = item }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 56)

            if let section = current, section.items.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(section.title.uppercased())
                            .font(Typo.caption2).tracking(0.8)
                            .foregroundStyle(Palette.textTertiary)
                            .padding(.trailing, 4)
                        ForEach(section.items) { item in
                            chip(item)
                        }
                    }
                    .padding(.horizontal, Space.gutter)
                }
                .frame(height: 40)
                .id(section)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.bottom, 4)
        .bottomHairline()
        .onChange(of: model.selection, initial: true) { _, item in SectionMemory.shared.note(item) }
    }

    private func tab(_ section: NavSection) -> some View {
        let on = current == section
        let badge = model.badge(for: section)
        return Button {
            model.selection = SectionMemory.shared.target(for: section)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: section.symbol).font(.system(size: 12, weight: .semibold))
                Text(section.title)
                if let badge {
                    Text(badge).font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(on ? Palette.onAccent.opacity(0.85) : Palette.riskReview)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(on ? Palette.onAccent : Palette.textPrimary)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background {
                if on { Capsule().fill(Palette.accentFill).matchedGeometryEffect(id: "tab", in: tabs) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func chip(_ item: SidebarItem) -> some View {
        let on = model.selection == item
        return Button { model.selection = item } label: {
            HStack(spacing: 6) {
                Text(item.title)
                if let badge = model.badge(for: item) {
                    Text(badge).monospacedDigit().foregroundStyle(on ? Palette.accentText : Palette.riskReview)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(on ? Palette.accentText : Palette.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background {
                if on {
                    Capsule().fill(Palette.accentSoft).matchedGeometryEffect(id: "chip", in: chips)
                } else {
                    Capsule().fill(Palette.surfaceCard.opacity(0.6))
                }
            }
            .overlay(Capsule().strokeBorder(on ? .clear : Palette.cardEdge))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Floating dock

/// Section icons in a floating pill at the bottom; sections with several modules open a popover.
struct DockBar: View {
    @Environment(AppModel.self) private var model
    @Namespace private var dock
    @State private var openSection: NavSection?

    private var current: NavSection? { model.selection.navSection }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(NavSection.allCases) { section in
                dockButton(section)
            }
            Rectangle().fill(Palette.separatorStrong).frame(width: 1, height: 32).padding(.horizontal, 6)
            ForEach(NavSection.utilities) { item in
                UtilityButton(item: item, isActive: model.selection == item) { model.selection = item }
            }
        }
        .padding(8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.cardEdge))
        .shadow(color: .black.opacity(0.14), radius: 18, y: 8)
        .onChange(of: model.selection, initial: true) { _, item in SectionMemory.shared.note(item) }
    }

    private func dockButton(_ section: NavSection) -> some View {
        let on = current == section
        let open = openSection == section
        return Button {
            if section.items.count == 1 {
                model.selection = section.items[0]
            } else {
                openSection = section
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: section.symbol).font(.system(size: 17, weight: .medium)).frame(height: 22)
                Text(section.shortTitle).font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(on ? Palette.onAccent : open ? Palette.accentText : Palette.textSecondary)
            .frame(width: 66, height: 52)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.accentFill)
                        .matchedGeometryEffect(id: "dock", in: dock)
                } else if open {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.accentSoft)
                }
            }
            .overlay(alignment: .topTrailing) {
                if model.badge(for: section) != nil, !on {
                    Circle().fill(Palette.viz4).frame(width: 8, height: 8).padding(9)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .popover(isPresented: Binding(get: { openSection == section }, set: { if !$0 { openSection = nil } }), arrowEdge: .top) {
            ModulePopover(section: section) { item in
                openSection = nil
                model.selection = item
            }
            .environment(model)
        }
    }
}

/// The modules of one section, two per row, with their badges.
private struct ModulePopover: View {
    @Environment(AppModel.self) private var model
    let section: NavSection
    let select: (SidebarItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(section.title).font(Typo.headline)
                Spacer()
                if let badge = model.badge(for: section) {
                    Text(badge).font(Typo.captionMedium.monospacedDigit()).foregroundStyle(Palette.riskReview)
                }
            }
            .padding(.horizontal, 4)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(Array(section.items.enumerated()), id: \.element) { index, item in
                    ModuleTile(item: item, badge: model.badge(for: item), isActive: model.selection == item) { select(item) }
                        .revealOnAppear(delay: Double(index) * 0.03, distance: 6)
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

private struct ModuleTile: View {
    let item: SidebarItem
    let badge: String?
    let isActive: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconTile(item.symbol, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary).lineLimit(1)
                    Text(badge ?? " ").font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.riskReview)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(isActive || hovering ? Palette.accentSoft : Palette.fillTrack.opacity(0.5),
                        in: RoundedRectangle(cornerRadius: Radius.callout, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
