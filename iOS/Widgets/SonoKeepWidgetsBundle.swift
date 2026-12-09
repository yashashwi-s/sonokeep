import SwiftUI
import WidgetKit

@main
struct SonoKeepWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SonoKeepNowPlayingWidget()
        SonoKeepPlaybackControlWidget()
        SonoKeepOpenControlWidget()
    }
}
