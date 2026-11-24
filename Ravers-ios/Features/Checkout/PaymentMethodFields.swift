import SwiftUI

/// UPI / card preference form (Android `PaymentMethodFields` in CheckoutShared.kt).
struct PaymentMethodFields: View {
    @Binding var draft: PaymentMethodDraft
    var editing = false

    var body: some View {
        let kinds = PaymentMethod.Kind.allCases
        VStack(alignment: .leading, spacing: RvSpace.l) {
            CheckoutSegmentedPicker(options: kinds.map(\.title), selected: kinds.firstIndex(of: draft.kind) ?? 0,
                                    enabled: !editing) { draft.kind = kinds[$0] }
            if draft.kind == .upi {
                CheckoutField(title: "UPI ID", text: $draft.upiID, placeholder: "name@bank", keyboard: .emailAddress, sensitive: true)
                Text("Enter your UPI ID. Never enter a UPI PIN.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            } else {
                CheckoutField(title: "Name on card", text: $draft.cardholderName, placeholder: "Name", sensitive: true)
                CheckoutMenuPicker(label: "Card network", value: $draft.cardBrand, options: PaymentMethodDraft.brands)
                CheckoutField(title: "Last four digits", text: $draft.cardLastFour, placeholder: "1234", keyboard: .numberPad, sensitive: true)
                HStack(alignment: .top, spacing: RvSpace.m) {
                    CheckoutField(title: "Expiry month", text: $draft.expiryMonth, placeholder: "MM", keyboard: .numberPad)
                    CheckoutField(title: "Expiry year", text: $draft.expiryYear, placeholder: "YYYY", keyboard: .numberPad)
                }
                Text("This saves a card preference only. Full card details will be entered securely when payments are available.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            }
        }
    }
}

/// Saved preferences list + new-preference form (Android `CheckoutPaymentChoice`, legacy mode).
struct CheckoutPaymentChoice: View {
    @Environment(PaymentMethodStore.self) private var store
    @Binding var selectedID: UUID?
    @Binding var draft: PaymentMethodDraft
    @State private var editingMethod: PaymentMethod?

    var body: some View {
        let enabled = !store.isBusy
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Payment preference")
            if store.isLoading && store.methods.isEmpty {
                RvLoader(barWidth: 3, height: 20).frame(maxWidth: .infinity).frame(height: 64)
            }
            ForEach(store.methods) { method in
                let valid = (try? PaymentMethodDraft(method: method).value()) != nil
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    CheckoutChoiceRow(selected: selectedID == method.id, enabled: enabled, onTap: { selectedID = method.id }) {
                        Image(systemName: method.kind == .upi ? "indianrupeesign.circle" : "creditcard")
                            .font(.system(size: 18)).foregroundStyle(Rv.red).frame(width: 20)
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Text(method.label).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                            Text(method.detail).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .privacySensitive()
                    HStack {
                        if !valid { Text("Update this preference before checkout.").rvStyle(RvType.bodyS).foregroundStyle(Rv.red) }
                        Spacer()
                        TextAction("EDIT", enabled: enabled) { editingMethod = method }
                            .accessibilityLabel("Edit \(method.kind.title) preference")
                    }
                }
            }
            if !store.methods.isEmpty {
                CheckoutChoiceRow(selected: selectedID == nil, enabled: enabled, onTap: { selectedID = nil }) {
                    Image(systemName: "plus").font(.system(size: 18)).foregroundStyle(Rv.red).frame(width: 20)
                    Text("Use a new UPI ID or card").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                    Spacer(minLength: 0)
                }
            }
            if selectedID == nil {
                PaymentMethodFields(draft: $draft)
                Text("Saved to your account for your next checkout. You can edit or remove it in Accounts & Settings.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
            if let error = store.errorMessage {
                RvBanner(message: error, actionTitle: "RETRY") { Task { await store.load() } }
            }
        }
        .task { await store.load() }
        .sheet(item: $editingMethod) { PaymentPreferenceEditor(method: $0) }
    }
}

/// Sheet for adding or editing a saved payment preference.
struct PaymentPreferenceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PaymentMethodStore.self) private var store
    let method: PaymentMethod?
    @State private var draft: PaymentMethodDraft
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(method: PaymentMethod? = nil) {
        self.method = method
        _draft = State(initialValue: PaymentMethodDraft(method: method))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RvSpace.l) {
                HStack {
                    VStack(alignment: .leading, spacing: RvSpace.xxs) {
                        Eyebrow("Payment preference", color: Rv.red)
                        Text(method == nil ? "ADD PREFERENCE" : "EDIT PREFERENCE").rvStyle(RvType.displayS)
                            .foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
                    }
                    Spacer()
                    CircleIconButton("xmark", label: "Cancel") { dismiss() }.disabled(isSaving)
                }
                PaymentMethodFields(draft: $draft, editing: method != nil)
                if let errorMessage { RvBanner(message: errorMessage) }
                RvButton("SAVE PREFERENCE", enabled: !store.isBusy && (try? draft.value()) != nil, loading: isSaving) {
                    Task {
                        isSaving = true
                        errorMessage = nil
                        defer { isSaving = false }
                        do { _ = try await store.save(draft); dismiss() }
                        catch { errorMessage = error.localizedDescription.isEmpty ? "Couldn't save this payment preference. Please retry." : error.localizedDescription }
                    }
                }
            }
            .frame(maxWidth: checkoutMaxWidth)
            .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.l)
            .frame(maxWidth: .infinity)
        }
        .presentationBackground(Rv.surface)
        .presentationCornerRadius(RvRadius.l)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isSaving)
    }
}
