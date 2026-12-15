import SwiftUI

package enum SpoilerExpandLogic {
    /// Закрытый спойлер — только шапка в одну строку (owner report
    /// 2026-12-06): фиксированного 4-строчного среза больше нет, тело
    /// закрытого спойлера не рендерится вовсе.
    package static var animation: Animation {
        .spring(response: 0.28, dampingFraction: 0.9)
    }
}
