import AppShellKit
import SwiftUI

/// The Money tab (redesign T6, restyle only): the summary (spent, bank lines, budget bar, to-buy
/// row) in one card, "Log spend", the latest expenses, and "Shopping and expenses" which pushes the
/// unchanged `TripMoneyView`. Totals come from the same `store.tripTotal` / `store.spend` as before.
struct TripMoneySection: View {
    let store: TripDetailStore
    let trip: Trip
    let familyID: UUID
    @Environment(FamilyStore.self) private var family

    @State private var editing: Expense?
    @State private var deleting: Expense?
    @State private var showConverter = false

    /// Expenses listed on the tab before "Shopping and expenses" is the way to the rest.
    private static let rowLimit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                SectionHeader(kind: .money, title: "Money")
                Menu {
                    Button("Log spend", systemImage: "plus") { logSpend() }
                    Button("Currency converter", systemImage: "dollarsign.arrow.circlepath") { showConverter = true }
                } label: {
                    Label("Money options", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Money options")
            }
            summaryCard
            if !store.purchasedExpenses.isEmpty { expensesCard }
        }
        .foldSafeSheet(item: $editing) { expense in
            ExpenseEditView(store: store, expense: expense, travelerNames: trip.travelers ?? [])
        }
        .foldSafeSheet(isPresented: $showConverter) { CurrencyConverterView() }
        .confirmDelete(item: $deleting,
                       title: { "Delete \($0.name.nilIfBlank ?? $0.category)?" },
                       message: { _ in "This removes it from the trip's spending." },
                       action: { expense in Task { await store.deleteExpense(expense) } })
    }

    /// Same defaults as "Add" in expenses mode on the Money screen.
    private func logSpend() {
        editing = Expense(tripID: store.tripID, category: ExpenseCategory.food.rawValue,
                          spentOn: trip.departDate ?? Date(), status: .purchased)
    }

    private var summaryCard: some View {
        let total = store.tripTotal
        let spend = store.spend
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spent so far").font(.footnote).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(TripFormat.money(total) ?? "$0").font(.title2.bold())
                            .foregroundStyle(FamilyPalette.ink)
                        if let budget = trip.budget, budget > 0, let b = TripFormat.money(budget) {
                            Text("of \(b)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: Theme.Spacing.s)
                Button { logSpend() } label: {
                    Label("Log spend", systemImage: "plus")
                }
                .buttonStyle(HorizonPrimaryButtonStyle())
            }

            if let bank = spend.bankOnlyShown {
                Text("Includes \(TripFormat.exactMoney(bank)) from the bank")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(spend.bankNotes, id: \.self) { note in
                Text(note).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let budget = trip.budget, budget > 0 {
                let over = total > budget
                HorizonProgressBar(kind: .money, fraction: total / budget)
                HStack {
                    Text("\(TripFormat.money(total) ?? "$0") of \(TripFormat.money(budget) ?? "$0")")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if over {
                        Label("Over by \(TripFormat.money(total - budget) ?? "")", systemImage: "exclamationmark.circle.fill")
                            .font(.footnote.weight(.semibold)).foregroundStyle(Color.red)
                    } else {
                        Text("\(TripFormat.money(budget - total) ?? "") left")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            NavigationLink {
                TripMoneyView(store: store, trip: trip, familyID: familyID)
            } label: {
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "cart").foregroundStyle(DataKind.money.color).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.shoppingItems.isEmpty ? "Build a shopping list"
                                                          : "\(store.shoppingToBuyCount) to buy")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(store.shoppingItems.isEmpty ? Color.secondary : FamilyPalette.ink)
                        if store.shoppingProjected > 0, let est = TripFormat.money(store.shoppingProjected) {
                            Text("\(est) est.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: Theme.Spacing.s)
                    Text("Shopping and expenses").font(.footnote.weight(.semibold))
                        .foregroundStyle(DataKind.money.color)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the Money screen")
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }

    private var expensesCard: some View {
        let all = store.purchasedExpenses
        let shown = Array(all.prefix(Self.rowLimit))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().padding(.leading, 56) }
                let editable = TripExpensePermission.canEdit(item, member: family.currentMember)
                // Someone else's expense opens read-only: the editor checks.
                Button { editing = item } label: {
                    ExpenseTabRow(item: item, bankMatch: store.spend.match(for: item.id))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(editable ? "Edit" : "View", systemImage: editable ? "pencil" : "eye") { editing = item }
                    if editable {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
                    }
                }
            }
            if all.count > shown.count {
                Divider().padding(.leading, 56)
                Text("\(all.count - shown.count) more in Shopping and expenses")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(Theme.Spacing.m)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonCard()
    }
}

/// One logged expense on the Money tab. Read-only: the whole row is the caller's Button, so it
/// holds no control of its own (the bank match is text here; "Count separately" stays on the Money screen).
private struct ExpenseTabRow: View {
    let item: Expense
    var bankMatch: TripSpend.Match?
    @Environment(FamilyStore.self) private var family

    private var subtitle: String {
        var parts = [item.category]
        if let from = item.purchasedFrom?.nilIfBlank { parts.append(from) }
        if let on = item.spentOn { parts.append(on.formatted(.dateTime.month(.abbreviated).day())) }
        if let by = item.paidBy, let name = family.memberName(id: by) { parts.append(name) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s + 4) {
            KindIconTile(.money, symbol: ExpenseCategory.icon(for: item.category), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name.nilIfBlank ?? item.category).font(.subheadline.weight(.medium))
                    .foregroundStyle(FamilyPalette.ink).lineLimit(1)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                if let match = bankMatch {
                    Text("matched to bank: \(TripFormat.exactMoney(TripSpend.dollars(fromCents: match.cents)))")
                        .font(.footnote).foregroundStyle(DataKind.money.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Spacing.s)
            if let amt = TripFormat.money(item.amountDollars) {
                Text(amt).font(.subheadline.weight(.semibold)).foregroundStyle(FamilyPalette.ink)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct PurchaseRow: View {
    let item: Expense
    /// Tapping the checkbox toggles purchased (shopping list). Pass nil in the
    /// expense ledger so the leading glyph is an inert category icon — un-logging
    /// an expense there is a long-press "Move to shopping" instead of a stray tap.
    var onToggle: (() -> Void)? = nil
    /// Shopping mode strikes through purchased items (checked off the list); the
    /// expense ledger shows them as plain rows (everything there is purchased).
    var strikeWhenPurchased: Bool = true
    /// The bank charge standing in for this expense, if any (TripSpend).
    var bankMatch: TripSpend.Match? = nil
    /// "Count separately" on an inferred match (device-local; the caller stores it).
    var onCountSeparately: (() -> Void)? = nil
    @Environment(FamilyStore.self) private var family
    @State private var confirmingSeparate = false

    var body: some View {
        // No Button wraps the row body — a full-row Button swallows the long-press
        // that `.draggable` needs, which broke drag-to-regroup. The caller adds the
        // tap-to-edit via `.onTapGesture`; only the checkbox stays a Button.
        HStack(spacing: 10) {
            if let onToggle {
                Button(action: onToggle) {
                    Image(systemName: item.status.systemImage)
                        .foregroundStyle(item.status == .purchased ? DataKind.money.color : .secondary)
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: ExpenseCategory.icon(for: item.category))
                    .foregroundStyle(DataKind.money.color)
                    .frame(width: 20)
            }

            VStack(alignment: .leading, spacing: 1) {
                // Expenses can be logged without a description; fall back to the
                // category so the ledger never shows a blank row.
                Text(item.name.nilIfBlank ?? item.category).lineLimit(1)
                    .strikethrough(strikeWhenPurchased && item.status == .purchased)
                    .foregroundStyle(strikeWhenPurchased && item.status == .purchased ? .secondary : .primary)
                if item.status == .inCart {
                    Text("In cart").font(.caption2).foregroundStyle(DataKind.money.color)
                } else if let from = item.purchasedFrom?.nilIfBlank {
                    Text(from).font(.caption2).foregroundStyle(.secondary)
                }
                if let match = bankMatch { bankNote(match) }
                if let notes = item.notes?.nilIfBlank {
                    Text(notes).font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
                }
                // Purchased items show who paid (the useful fact on an expense);
                // to-buy items show who added them to the list.
                if item.status == .purchased, let by = item.paidBy, let name = family.memberName(id: by) {
                    Text("Purchased by \(name)").font(.caption2).foregroundStyle(.tertiary)
                } else if let by = item.loggedBy, let name = family.memberName(id: by) {
                    Text("Added by \(name)").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if let amt = TripFormat.money(item.amountDollars) {
                Text(amt).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            }
            if let url = item.linkURL {
                Link(destination: url) { Image(systemName: "link").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(DataKind.money.color)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

extension PurchaseRow {
    /// "matched to bank: $52.40". An inferred match is a button offering "Count separately".
    /// Wraps instead of widening the card at accessibility sizes.
    @ViewBuilder
    fileprivate func bankNote(_ match: TripSpend.Match) -> some View {
        let text = "matched to bank: \(TripFormat.exactMoney(TripSpend.dollars(fromCents: match.cents)))"
        let note = Text(text).font(.caption2).foregroundStyle(DataKind.money.color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        if match.inferred, let onCountSeparately {
            Button { confirmingSeparate = true } label: { note }
                .buttonStyle(.plain)
                .accessibilityLabel(text)
                .accessibilityHint("Offers to count this separately")
                .confirmationDialog("Matched to a bank charge", isPresented: $confirmingSeparate,
                                    titleVisibility: .visible) {
                    Button("Count separately", action: onCountSeparately)
                    Button("Keep matched", role: .cancel) {}
                } message: {
                    Text("Counting separately adds the bank charge and this item as two purchases. It only changes this device.")
                }
        } else {
            note.accessibilityLabel(text)
        }
    }
}

struct PurchaseEditView: View {
    let store: TripDetailStore
    let familyID: UUID
    @Environment(FamilyStore.self) private var family
    @Environment(TripsStore.self) private var trips
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Expense
    @State private var amountText: String
    @State private var categoryText: String
    @State private var storeText: String
    @State private var isSaving = false
    /// Shared category vocabulary (same values Expenses use), so a checked-off
    /// item logs under the category it was filed in — no more everything → Merch.
    let categoryOptions: [String]

    init(store: TripDetailStore, familyID: UUID, item: Expense, categoryOptions: [String]) {
        self.store = store
        self.familyID = familyID
        self.categoryOptions = categoryOptions
        _draft = State(initialValue: item)
        _amountText = State(initialValue: item.amount == 0 ? "" : String(format: "%.2f", item.amount))
        _categoryText = State(initialValue: item.category)
        _storeText = State(initialValue: item.purchasedFrom ?? "")
    }

    /// A new item is always hers to save (it gets her `logged_by`); an existing one
    /// only for an admin or whoever added it (horizon#7). Otherwise read-only.
    private var canEdit: Bool {
        guard store.expenses.contains(where: { $0.id == draft.id }) else { return true }
        return TripExpensePermission.canEdit(draft, member: family.currentMember)
    }

    private var nameBinding: Binding<String> {
        Binding(get: { draft.description ?? "" }, set: { draft.description = $0.nilIfBlank })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Item", text: nameBinding)
                    Picker("Status", selection: $draft.status) {
                        ForEach(PurchaseStatus.allCases, id: \.self) { s in
                            Label(s.label, systemImage: s.systemImage).tag(s)
                        }
                    }
                }
                Section("Category") {
                    ComboField(placeholder: "Search or add a category", text: $categoryText,
                               options: categoryOptions.map { .init(id: $0, name: $0, icon: ExpenseCategory.icon(for: $0)) },
                               pickIcon: "tag")
                }
                Section("Where") {
                    ComboField(placeholder: "Search or add a store / place", text: $storeText,
                               options: trips.shoppingStores.map { .init(id: $0.id.uuidString, name: $0.name, icon: "mappin.and.ellipse") },
                               pickIcon: "mappin.and.ellipse",
                               onAdd: { name in
                                   Task { await trips.createShoppingStore(familyID: familyID, name: name) }
                               })
                }
                Section("Details") {
                    TextField("Amount (USD)", text: $amountText)
                        #if !targetEnvironment(macCatalyst)
                        .keyboardType(.decimalPad)
                        #endif
                    TextField("Link (product URL)", text: Binding(
                        get: { draft.link ?? "" }, set: { draft.link = $0.nilIfBlank }))
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        #if !targetEnvironment(macCatalyst)
                        .textInputAutocapitalization(.never)
                        #endif
                }
                Section("Notes") {
                    TextField("Paste model, item #, specs…", text: Binding(
                        get: { draft.notes ?? "" }, set: { draft.notes = $0.nilIfBlank }),
                        axis: .vertical)
                        .lineLimit(2...8)
                }
            }
            .disabled(!canEdit)
            .navigationTitle(!canEdit ? "Item" : (draft.description ?? "").isEmpty ? "New Item" : "Edit Item")
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(canEdit ? "Cancel" : "Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if !canEdit {
                        EmptyView()
                    } else if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { isSaving = true; Task { await save() } }
                            .disabled((draft.description ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    private func save() async {
        draft.category = categoryText.nilIfBlank ?? ExpenseCategory.other.rawValue
        draft.purchasedFrom = storeText.nilIfBlank
        // Persist a brand-new store name to the managed list so it's reusable.
        if let name = storeText.nilIfBlank, trips.store(named: name) == nil {
            await trips.createShoppingStore(familyID: familyID, name: name)
        }
        draft.amount = Double(amountText.replacingOccurrences(of: ",", with: "")) ?? 0
        // Record who added the item (the shopping flow never set this before).
        if draft.loggedBy == nil { draft.loggedBy = family.currentMember?.id }
        // Marking purchased here defaults the payer to the current member.
        if draft.isPurchased, draft.paidBy == nil {
            draft.paidBy = family.currentMember?.id
            if draft.spentOn == nil { draft.spentOn = Date() }
        }
        // On a refusal or failure the store has shown the alert; keep the sheet
        // (and her typing) so she can retry or cancel.
        if await store.saveExpense(draft, splits: store.splits(for: draft)) { dismiss() }
        else { isSaving = false }
    }
}
