import XCTest
@testable import PricingStudioCore

final class HorizonAccountPresentationTests: XCTestCase {

    func testPresentsPlanPeriodRenewalAndInvoice() {
        let start = Date(timeIntervalSince1970: 1_764_547_200) // 2025-12-01
        let end = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        let snapshot = HorizonAccountSnapshot(
            organizationId: "org-1",
            subscription: HorizonSubscription(
                id: "sub-1",
                organizationId: "org-1",
                billingPlan: "PRO",
                currentPeriodStart: start,
                currentPeriodEnd: end
            ),
            invoice: HorizonInvoice(
                id: "inv-1",
                amountDue: "12.50",
                status: "draft",
                dueDate: end
            )
        )
        let presentation = HorizonAccountPresenter.present(snapshot)
        XCTAssertEqual(presentation.planLabel, "Pro")
        XCTAssertEqual(presentation.statusLabel, "Current")
        XCTAssertTrue(presentation.periodLabel.contains("2025"), presentation.periodLabel)
        XCTAssertTrue(presentation.periodLabel.contains("2026"), presentation.periodLabel)
        XCTAssertEqual(presentation.renewalLabel, HorizonMetricsPresentation.datedLabel(end))
        XCTAssertEqual(presentation.invoiceTotalLabel, "$12.50")
        XCTAssertEqual(presentation.invoiceStatusLabel, "Draft")
        XCTAssertNil(presentation.subscriptionMessage)
        XCTAssertNil(presentation.invoiceMessage)
    }

    func testInternalPlanNamesStayReadable() {
        XCTAssertEqual(HorizonMetricsPresentation.billingPlanLabel("PRO_INTERNAL"), "Pro Internal")
        XCTAssertEqual(HorizonMetricsPresentation.billingPlanLabel("HOBBY"), "Hobby")
        XCTAssertEqual(HorizonMetricsPresentation.billingPlanLabel(""), "—")
        XCTAssertEqual(HorizonMetricsPresentation.invoiceStatusLabel("issued"), "Issued")
    }

    func testPartialBillingFailuresUseFriendlyCopy() {
        let snapshot = HorizonAccountSnapshot(
            organizationId: "org-1",
            subscription: nil,
            invoice: nil,
            subscriptionError: HorizonMetricsErrorCopy.billingForbidden,
            invoiceError: HorizonMetricsErrorCopy.invoiceNotFound
        )
        let presentation = HorizonAccountPresenter.present(snapshot)
        XCTAssertEqual(presentation.planLabel, "—")
        XCTAssertEqual(presentation.invoiceTotalLabel, "—")
        XCTAssertEqual(presentation.subscriptionMessage, HorizonMetricsErrorCopy.billingForbidden)
        XCTAssertEqual(presentation.invoiceMessage, HorizonMetricsErrorCopy.invoiceNotFound)
        XCTAssertFalse(presentation.subscriptionMessage?.contains("{") ?? true)
    }

    func testBillingErrorCopyNeverShowsRawJSON() {
        let forbidden = HorizonMetricsErrorCopy.billingDisplay(HorizonMetricsError.forbidden)
        let missing = HorizonMetricsErrorCopy.billingDisplay(HorizonMetricsError.notFound, invoice: true)
        XCTAssertEqual(forbidden, HorizonMetricsErrorCopy.billingForbidden)
        XCTAssertEqual(missing, HorizonMetricsErrorCopy.invoiceNotFound)
        let json = HorizonMetricsErrorCopy.billingDisplay(
            HorizonMetricsError.httpError(statusCode: 500, message: #"{"message":"nope"}"#)
        )
        XCTAssertFalse(json.contains("{"), json)
    }

    func testInvoicePeriodFillsInWhenSubscriptionPeriodIsMissing() {
        let start = Date(timeIntervalSince1970: 1_764_547_200)
        let snapshot = HorizonAccountSnapshot(
            organizationId: "org-1",
            subscription: HorizonSubscription(
                id: "sub-1",
                organizationId: "org-1",
                billingPlan: "HOBBY"
            ),
            invoice: HorizonInvoice(
                id: "inv-1",
                amountDue: "0.00",
                status: "draft",
                targetDate: start,
                billingPeriodStart: start
            )
        )
        let presentation = HorizonAccountPresenter.present(snapshot)
        XCTAssertEqual(presentation.planLabel, "Hobby")
        XCTAssertTrue(presentation.periodLabel.hasPrefix("From "), presentation.periodLabel)
        XCTAssertEqual(presentation.renewalLabel, HorizonMetricsPresentation.datedLabel(start))
        XCTAssertEqual(presentation.invoiceTotalLabel, "$0.00")
    }
}
