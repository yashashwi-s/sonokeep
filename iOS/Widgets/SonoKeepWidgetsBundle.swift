import SwiftUI
import WidgetKit

@main
struct SonoKeepWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SonoKeepNowPlayingWidget()
        if #available(iOS 18.0, *) {
            SonoKeepPlaybackControlWidget()
            SonoKeepOpenControlWidget()
        }
    }
}
