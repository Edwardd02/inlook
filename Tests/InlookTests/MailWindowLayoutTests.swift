import Foundation
import Testing
@testable import inlook

@Suite("主窗口比例")
struct MailWindowLayoutTests {
    @Test func sizeFollowsVisibleFrame() {
        #expect(MailWindowLayout.initialSize(in: CGSize(width: 1440, height: 850))
                == CGSize(width: 1224, height: 765))
        #expect(MailWindowLayout.initialSize(in: CGSize(width: 2560, height: 1400))
                == CGSize(width: 2176, height: 1260))
    }

    @Test func smallScreensRespectAvailableSpace() {
        #expect(MailWindowLayout.initialSize(in: CGSize(width: 1024, height: 650))
                == CGSize(width: 960, height: 600))
        #expect(MailWindowLayout.initialSize(in: CGSize(width: 920, height: 580))
                == CGSize(width: 920, height: 580))
    }

    @Test func columnsFollowWindowWidth() {
        let compact = MailWindowLayout.columns(for: 1224)
        #expect(compact.sidebar == 200)
        #expect(compact.list == 280)
        let reference = MailWindowLayout.columns(for: 1600)
        #expect(reference.sidebar == 254)
        #expect(reference.list == 302)
        let wide = MailWindowLayout.columns(for: 2176)
        #expect(wide.sidebar == 345)
        #expect(wide.list == 411)
    }
}
