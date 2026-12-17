import AppKit
import SwiftUI

/// Quiet, opaque look: system window background, plain cards, one accent (the system accent color).
/// Follows the system light/dark appearance.
enum Ray {
    static let card = Color(nsColor: .controlBackgroundColor)
    static let hairline = Color.primary.opacity(0.08)
    static let sidebar = Color.primary.opacity(0.035)
}

/// Native switch, label on the left and switch on the right.
struct RaySwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            Toggle("", isOn: configuration.$isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
}

/// Label on the left, control on the right.
struct RayLabeledStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.frame(minWidth: 72, alignment: .leading)     // lines up text fields
            Spacer(minLength: 8)
            configuration.content
        }
    }
}

/// Page scaffold: title + cards, scrolling.
struct RayPage<Content: View>: View {
    let page: SettingsPage
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title).font(.system(size: 22, weight: .bold))
                    Text(page.subtitle).font(.callout).foregroundStyle(.secondary)
                }
                content
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .toggleStyle(RaySwitchStyle())
        .labeledContentStyle(RayLabeledStyle())
    }
}

/// A titled card; children become rows separated by hairlines.
struct RaySection<Content: View, Header: View, Footer: View>: View {
    private let content: Content
    private let header: Header
    private let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content(); self.header = header(); self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        row.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                        if row.id != rows.last?.id {
                            Rectangle().fill(Ray.hairline).frame(height: 1).padding(.leading, 14)
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ray.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ray.hairline))
            footer
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }
}

extension RaySection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension RaySection where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

extension RaySection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

/// Left navigation: pages + status. Monochrome icons; the selection uses the accent color.
struct RaySidebar: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var l10n = L10nState.shared

    var body: some View {
        let _ = l10n.language
        VStack(alignment: .leading, spacing: 2) {
            Text("SideRay")
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.top, 40)
                .padding(.bottom, 12)
            ForEach(SettingsPage.allCases) { page in
                let selected = model.tab == page.rawValue
                Button {
                    model.tab = page.rawValue
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: page.symbol)
                            .font(.system(size: 13))
                            .frame(width: 18)
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                        Text(page.title)
                            .font(.system(size: 13, weight: selected ? .medium : .regular))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.14))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(model.state.paused ? Color.orange : Color.green).frame(width: 7, height: 7)
                Text(model.state.paused ? L10n.s("已暂停观察", "Watching paused") : L10n.s("正在观察", "Watching")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .padding(.horizontal, 8)
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background(Ray.sidebar.ignoresSafeArea())
    }
}
