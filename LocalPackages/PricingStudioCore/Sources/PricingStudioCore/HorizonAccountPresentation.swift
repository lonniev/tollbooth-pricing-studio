import Foundation

/// Org-level Horizon subscription and upcoming invoice, with friendly
/// copy when a billing route is forbidden or missing.
public struct HorizonAccountSnapshot: Equatable, Sendable {
    public var organizationId: String
    public var subscription: HorizonSubscription?
    public var invoice: HorizonInvoice?
    public var subscriptionError: String?
    public var invoiceError: String?
    public var fetchedAt: Date

    public init(
        organizationId: String,
        subscription: HorizonSubscription? = nil,
        invoice: HorizonInvoice? = nil,
        subscriptionError: String? = nil,
        invoiceError: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.organizationId = organizationId
        self.subscription = subscription
        self.invoice = invoice
        self.subscriptionError = subscriptionError
        self.invoiceError = invoiceError
        self.fetchedAt = fetchedAt
    }

    public var hasAnyBilling: Bool {
        subscription != nil || invoice != nil
    }
}

/// Compact labels for the Prefect Horizon account card.
public struct HorizonAccountPresentation: Equatable, Sendable {
    public var planLabel: String
    public var statusLabel: String
    public var periodLabel: String
    public var renewalLabel: String
    public var invoiceTotalLabel: String
    public var invoiceStatusLabel: String
    public var subscriptionMessage: String?
    public var invoiceMessage: String?

    public init(
        planLabel: String = "—",
        statusLabel: String = "—",
        periodLabel: String = "—",
        renewalLabel: String = "—",
        invoiceTotalLabel: String = "—",
        invoiceStatusLabel: String = "—",
        subscriptionMessage: String? = nil,
        invoiceMessage: String? = nil
    ) {
        self.planLabel = planLabel
        self.statusLabel = statusLabel
        self.periodLabel = periodLabel
        self.renewalLabel = renewalLabel
        self.invoiceTotalLabel = invoiceTotalLabel
        self.invoiceStatusLabel = invoiceStatusLabel
        self.subscriptionMessage = subscriptionMessage
        self.invoiceMessage = invoiceMessage
    }
}

public enum HorizonAccountPresenter {
    public static func present(_ snapshot: HorizonAccountSnapshot) -> HorizonAccountPresentation {
        var presentation = HorizonAccountPresentation()

        if let subscription = snapshot.subscription {
            presentation.planLabel = HorizonMetricsPresentation.billingPlanLabel(subscription.billingPlan)
            presentation.statusLabel = "Current"
            presentation.periodLabel = periodLabel(
                start: subscription.currentPeriodStart,
                end: subscription.currentPeriodEnd
            )
            presentation.renewalLabel = HorizonMetricsPresentation.datedLabel(subscription.currentPeriodEnd)
        } else if let error = snapshot.subscriptionError, !error.isEmpty {
            presentation.subscriptionMessage = error
        }

        if let invoice = snapshot.invoice {
            presentation.invoiceTotalLabel = HorizonMetricsPresentation.invoiceAmountUSD(invoice.amountDue)
            presentation.invoiceStatusLabel = HorizonMetricsPresentation.invoiceStatusLabel(invoice.status)
            if presentation.renewalLabel == "—", let due = invoice.dueDate ?? invoice.targetDate {
                presentation.renewalLabel = HorizonMetricsPresentation.datedLabel(due)
            }
            if presentation.periodLabel == "—" {
                presentation.periodLabel = periodLabel(
                    start: invoice.billingPeriodStart,
                    end: invoice.billingPeriodEnd
                )
            }
        } else if let error = snapshot.invoiceError, !error.isEmpty {
            presentation.invoiceMessage = error
        }

        return presentation
    }

    public static func periodLabel(start: Date?, end: Date?) -> String {
        switch (start, end) {
        case let (start?, end?):
            return "\(HorizonMetricsPresentation.datedLabel(start)) – \(HorizonMetricsPresentation.datedLabel(end))"
        case let (start?, nil):
            return "From \(HorizonMetricsPresentation.datedLabel(start))"
        case let (nil, end?):
            return "Until \(HorizonMetricsPresentation.datedLabel(end))"
        default:
            return "—"
        }
    }
}
