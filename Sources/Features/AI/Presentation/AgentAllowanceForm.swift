import SwiftUI

struct AgentAllowanceForm: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("3012.agent.allowance") private var enabled = false
    @AppStorage("3012.agent.tokens") private var tokens = 100000
    @AppStorage("3012.agent.minutes") private var minutes = 30
    @AppStorage("3012.agent.rate") private var rate = 0.0
    @AppStorage("3012.agent.usd") private var usd = 0.0

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Toggle("Auto · Agent", isOn: $enabled)
                    Picker("Tokens", selection: $tokens) {
                        ForEach([25000,50000,100000,250000,500000,1000000,2000000], id: \.self) { n in Text("\(n)").tag(n) }
                    }
                    Stepper("\(minutes) min", value: $minutes, in: 5...120, step: 5)
                }
                Section {
                    HStack {
                        Text("USD / 1M tokens")
                        TextField("0", value: $rate, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("USD / run")
                        TextField("0", value: $usd, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    let limit = AgentRunAllowance(tokens: tokens, usd: usd, rate: rate, seconds: minutes * 60)
                    Text("≤ \(limit.ceiling) tokens · ≤ 128×").font(.footnote.monospacedDigit())
                    if usd > 0 && rate <= 0 {
                        Label("USD / 1M tokens > 0", systemImage: "exclamationmark.triangle").foregroundColor(.orange)
                    }
                } footer: {
                    Text(L10n.tr("Ước tính theo đơn giá bạn nhập. Đặt cả hai số để giới hạn USD. Kiểm tra trước từng lượt, có thể vượt khi đang chạy. Tiếp tục sẽ tính lại từ đầu. Tắt thử lại và đổi model tự động trong Auto.", "Estimates use your rate. Set both fields for a USD limit. Checked between turns, overages are possible. Continuing resets the budget. No automatic retries or model switching in Auto.", zh: "按输入费率估算。填写两项以限制美元。每轮前检查，可能超支。继续将重置预算，不自动重试或切换模型。", ja: "両方入力すると米ドルで概算。各ターン前に確認し、超過する場合があります。再開でリセット。再試行とモデル切替は無効です。", ko: "두 값으로 비용을 추정합니다. 매 턴 전 확인하며 초과할 수 있습니다. 재개 시 초기화되며 자동 재시도와 모델 전환은 꺼집니다.", ru: "Заполните оба поля для оценки в USD. Проверка перед шагом, возможно превышение. Продолжение сбрасывает бюджет. Нет автоповторов и смены модели.", es: "Rellena ambos campos para estimar USD. Se comprueba entre turnos y puede excederse. Continuar reinicia el presupuesto. Sin reintentos ni cambios automáticos de modelo."))
                }
            }.navigationTitle("Agent · Auto")
                .toolbar { Button(L10n.tr("Đóng", "Close")) { dismiss() } }
        }.navigationViewStyle(.stack)
    }
}
