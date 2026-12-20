import SwiftUI
import WidgetKit

@main
struct SideAWidgetBundle: WidgetBundle {
    var body: some Widget {
        ArtistPileWidget()
    }
}

struct ArtistPileWidget: Widget {
    let kind = "SideAArtistPile"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ArtistPileProvider()) { entry in
            ArtistPileWidgetView(entry: entry)
        }
        .configurationDisplayName("唱片堆")
        .description("展示 3 张或 9 张唱片封面，定时随机翻换一张。点封面打开专辑。")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
