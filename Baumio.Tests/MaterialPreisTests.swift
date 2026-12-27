import XCTest
@testable import Baumio_

@MainActor
final class MaterialPreisTests: XCTestCase {
    private func zeile(_ json: String) throws -> SupabaseMaterialRow {
        try JSONDecoder().decode(SupabaseMaterialRow.self, from: Data(json.utf8))
    }

    func testNurSchaetzpreis() throws {
        let m = try zeile(#"{"id":"11111111-1111-1111-1111-111111111111","name":"Fliesen","quantity":10,"price_estimated":30}"#).appMaterial
        XCTAssertEqual(m.priceEstimated, 30)
        XCTAssertNil(m.priceActual)
        XCTAssertEqual(m.price, 30)
    }

    func testNurIstPreis() throws {
        let m = try zeile(#"{"id":"11111111-1111-1111-1111-111111111111","name":"Fliesen","quantity":10,"price_actual":28.5}"#).appMaterial
        XCTAssertNil(m.priceEstimated)
        XCTAssertEqual(m.priceActual, Decimal(string: "28.5"))
        XCTAssertEqual(m.price, Decimal(string: "28.5"))
    }

    func testBeidePreiseIstGewinnt() throws {
        let m = try zeile(#"{"id":"11111111-1111-1111-1111-111111111111","name":"Fliesen","quantity":10,"price_estimated":30,"price_actual":25}"#).appMaterial
        XCTAssertEqual(m.priceEstimated, 30)
        XCTAssertEqual(m.priceActual, 25)
        XCTAssertEqual(m.price, 25)
    }

    func testSummeNutztIstPreis() throws {
        let m = try zeile(#"{"id":"11111111-1111-1111-1111-111111111111","name":"Fliesen","quantity":10,"price_estimated":30,"price_actual":25,"status":"bestellt"}"#).appMaterial
        let model = BaumioAppViewModel()
        let s = model.materialCostShares(m)
        XCTAssertEqual(s.planned, 250)
        XCTAssertEqual(s.ordered, 250)
    }

    private func json(_ u: UpdateSupabaseMaterial) throws -> [String: Any] {
        let data = try JSONEncoder().encode(u)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testUpdatePayloadEnthaeltBeidePreise() throws {
        let d = try json(UpdateSupabaseMaterial(name: "A", quantity: 2, unit: "Stück", supplier: nil, articleNumber: nil,
                                                priceEstimated: 30, priceActual: 25, status: "geplant", notes: nil, link: nil))
        XCTAssertEqual((d["price_estimated"] as? NSNumber)?.doubleValue, 30)
        XCTAssertEqual((d["price_actual"] as? NSNumber)?.doubleValue, 25)
        XCTAssertNil(d["order_date"])
        XCTAssertNil(d["delivery_date_actual"])
    }

    func testUpdatePayloadLeerIstNull() throws {
        let d = try json(UpdateSupabaseMaterial(name: "A", quantity: 2, unit: "Stück", supplier: nil, articleNumber: nil,
                                                priceEstimated: nil, priceActual: nil, status: "geplant", notes: nil, link: nil))
        XCTAssertTrue(d["price_estimated"] is NSNull)
        XCTAssertTrue(d["price_actual"] is NSNull)
    }

    func testNeuAnlageSendetIstPreisNurWennGesetzt() throws {
        func payload(_ ist: Decimal?) throws -> [String: Any] {
            let n = NewSupabaseMaterial(projectID: UUID(), name: "A", quantity: 1, unit: "Stück", supplier: nil, articleNumber: nil,
                                        priceEstimated: 10, priceActual: ist, status: "geplant", orderDate: nil, deliveryDate: nil, notes: nil, link: nil)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(n)) as? [String: Any])
        }
        XCTAssertNil(try payload(nil)["price_actual"])
        XCTAssertEqual((try payload(12)["price_actual"] as? NSNumber)?.doubleValue, 12)
    }

    func testStatusDatenNurWennNochLeer() {
        var m = MaterialItem(name: "A", quantity: 1, unit: "Stück", supplier: "", articleNumber: "", priceEstimated: 1, priceActual: nil,
                             deliveryStatus: "Geplant", trade: "", notes: "")
        let d1 = BaumioAppViewModel.materialStatusDates(m, status: "bestellt", today: "2026-12-23")
        XCTAssertEqual(d1.orderDate, "2026-12-23")
        XCTAssertNil(d1.deliveryDateActual)
        let d2 = BaumioAppViewModel.materialStatusDates(m, status: "geliefert", today: "2026-12-23")
        XCTAssertEqual(d2.deliveryDateActual, "2026-12-23")
        m.orderDate = "2026-12-01"
        m.deliveryDateActual = "2026-12-10"
        XCTAssertNil(BaumioAppViewModel.materialStatusDates(m, status: "bestellt", today: "2026-12-23").orderDate)
        XCTAssertNil(BaumioAppViewModel.materialStatusDates(m, status: "geliefert", today: "2026-12-23").deliveryDateActual)
    }

    // MARK: Mängel-Pin (#DEF-Kopf, wie vom Web geschrieben)

    func testWebKopfMitPinWirdGelesenUndUnveraendertZurueckgeschrieben() {
        let raw = "#DEF:trade=Elektro;Sanitär,resp=Müller,dead=2026-12-31,px=0.4500,py=0.6200\nSteckdose fehlt"
        let d = DefectMetaCoder.decode(raw)
        XCTAssertEqual(d.trade, "Elektro,Sanitär")
        XCTAssertEqual(d.responsible, "Müller")
        XCTAssertEqual(d.pinX, 0.45)
        XCTAssertEqual(d.pinY, 0.62)
        XCTAssertEqual(d.description, "Steckdose fehlt")
        let neu = DefectMetaCoder.encode(trade: d.trade, responsible: d.responsible, deadline: d.deadline, userNotes: d.description, pinX: d.pinX, pinY: d.pinY)
        XCTAssertEqual(neu, raw)
    }
}
