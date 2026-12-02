import SwiftUI

struct GlobalAssetsRankingView: View {
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    @Environment(\.scenePhase) private var scenePhase
    let store: GlobalRankingStore

    var body: some View {
        Group {
            if let ranking = store.globalAssets {
                let lastAssetID = ranking.assets.last?.id
                ScrollView {
                    LazyVStack(spacing: 0) {
                        overview(ranking)
                        if store.globalAssetsLoadFailed {
                            Button {
                                Task { await store.loadGlobalAssets(force: true) }
                            } label: {
                                Text("更新失败，点击重试")
                                    .font(.caption)
                                    .padding(.horizontal, InvestmentDesign.pageInset)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                        }
                        rankingHeader
                        ForEach(ranking.assets) { asset in
                            assetRow(asset)
                                .overlay(alignment: .bottom) {
                                    if asset.id != lastAssetID {
                                        Divider()
                                            .overlay(InvestmentDesign.divider)
                                            .padding(.leading, 56)
                                    }
                                }
                        }
                        sourceFooter(ranking)
                    }
                    .padding(.bottom, 64)
                }
                .scrollIndicators(.hidden)
            } else if store.isLoadingGlobalAssets || !store.globalAssetsLoadFailed {
                ContentLoadingPlaceholder(title: "正在读取全球资产排名")
            } else {
                ContentUnavailableView {
                    Label("全球资产排名暂不可用", systemImage: "chart.bar.xaxis")
                } description: {
                    Text("排名数据暂不可用，请稍后重试")
                } actions: {
                    Button("重新加载") { Task { await store.loadGlobalAssets() } }
                        .buttonStyle(.borderedProminent)
                }
                .frame(minHeight: 320)
            }
        }
        .background(InvestmentDesign.surface)
        .task(id: rootTabIsActive && scenePhase == .active) {
            guard rootTabIsActive, scenePhase == .active else { return }
            while !Task.isCancelled {
                await store.loadGlobalAssets()
                do { try await Task.sleep(for: .seconds(300)) }
                catch { return }
            }
        }
    }

    private func overview(_ ranking: GlobalAssetsRanking) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Text("按总市值排名")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(ranking.assets.count) 项")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let collectedAt = marketISODate(ranking.fetchedAt) {
                Label("采集于 \(collectedAt.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let leader = ranking.assets.first {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("当前市值最高")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            assetIcon(leader, size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(leader.name)
                                    .font(.system(size: 20, weight: .bold))
                                    .lineLimit(1)
                                Text(leader.symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(GlobalAssetsFormat.marketCap(leader.marketCapUSD))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.62)
                            .lineLimit(1)
                        change(leader.change24HPercent, label: "24h")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .researchPanel(fill: ResearchDesign.fill)
        .padding(.horizontal, ResearchDesign.inset)
        .padding(.top, 10)
    }

    private var rankingHeader: some View {
        HStack {
            Text("资产市值排名").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("24h / 7d 涨跌")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, InvestmentDesign.pageInset)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { Divider().overlay(InvestmentDesign.divider) }
    }

    private func sourceFooter(_ ranking: GlobalAssetsRanking) -> some View {
        Link(destination: ranking.sourceURL) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(InvestmentDesign.accent)
                Text("数据来源：\(ranking.sourceName)。点按查看原始数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, InvestmentDesign.pageInset)
        .padding(.top, 18)
        .overlay(alignment: .top) {
            Divider().overlay(InvestmentDesign.divider)
        }
    }

    private func assetRow(_ asset: GlobalAsset) -> some View {
        let marketCap = GlobalAssetsFormat.marketCap(asset.marketCapUSD)
        let identity = VStack(alignment: .leading, spacing: 2) {
            Text(asset.name).font(.body.weight(.semibold))
            Text(asset.symbol).font(.caption).foregroundStyle(.secondary)
        }
        let amount = Text(marketCap)
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
        let dayChange = change(asset.change24HPercent, label: "24h")
        let weekChange = change(asset.change7DPercent, label: "7d")

        return HStack(spacing: 9) {
            Text(asset.rank.formatted())
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: 22, alignment: .trailing)
            assetIcon(asset, size: 28)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    identity.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        amount
                        HStack(spacing: 6) {
                            dayChange
                            weekChange
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 3) {
                    identity
                    amount
                    dayChange
                    weekChange
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, ResearchDesign.inset)
        .padding(.vertical, 6)
        .frame(minHeight: 62)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(asset.rank) 名，\(asset.name)，\(asset.symbol)")
        .accessibilityValue("市值 \(marketCap)，24 小时涨跌 \(asset.change24HPercent, specifier: "%.2f")%，7 天涨跌 \(asset.change7DPercent, specifier: "%.2f")%")
    }

    private func assetIcon(_ asset: GlobalAsset, size: CGFloat) -> some View {
        AsyncImage(url: MediaURL.image(asset.iconURL)) { phase in
            if case let .success(image) = phase {
                image.resizable().scaledToFit()
            } else {
                ZStack {
                    Circle().fill(InvestmentDesign.secondarySurface)
                    Text(String(asset.symbol.prefix(1)))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private func change(_ value: Double, label: String) -> some View {
        Text("\(label) \(value >= 0 ? "+" : "")\(value, specifier: "%.2f")%")
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(value >= 0 ? InvestmentDesign.gain : InvestmentDesign.loss)
    }

}

enum GlobalAssetsFormat {
    static func marketCap(_ value: Double) -> String {
        if value >= 1_000_000_000_000 {
            return String(format: "$%.2f 万亿", value / 1_000_000_000_000)
        }
        if value >= 100_000_000 {
            return String(format: "$%.0f 亿", value / 100_000_000)
        }
        return value.formatted(.currency(code: "USD").precision(.fractionLength(0...2)))
    }
}
