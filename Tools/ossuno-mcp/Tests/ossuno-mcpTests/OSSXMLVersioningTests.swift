import Foundation
import XCTest
@testable import ossuno_mcp

final class OSSXMLVersioningTests: XCTestCase, @unchecked Sendable {
    func testParsesEnabledSuspendedAndUnconfiguredStates() throws {
        XCTAssertEqual(
            try parse("<VersioningConfiguration><Status>Enabled</Status></VersioningConfiguration>"),
            .enabled
        )
        XCTAssertEqual(
            try parse("<VersioningConfiguration><Status>Suspended</Status></VersioningConfiguration>"),
            .suspended
        )
        XCTAssertEqual(try parse("<VersioningConfiguration/>"), .unconfigured)
        XCTAssertEqual(
            try parse("<VersioningConfiguration><Status>  </Status></VersioningConfiguration>"),
            .unconfigured
        )
    }

    func testRejectsUnknownStatusAndUnexpectedRoot() {
        XCTAssertThrowsError(
            try parse("<VersioningConfiguration><Status>Future</Status></VersioningConfiguration>")
        ) { error in
            XCTAssertEqual((error as? OSSServiceError)?.code, "InvalidVersioningStatus")
        }
        XCTAssertThrowsError(try parse("<NotVersioning/>")) { error in
            XCTAssertEqual((error as? OSSServiceError)?.code, "InvalidVersioningResponse")
        }
    }

    private func parse(_ xml: String) throws -> OSSBucketVersioningStatus {
        try OSSXML.bucketVersioningStatus(from: Data(xml.utf8))
    }

    func testDeletionOnlyTrustsUnambiguousVersionConfiguration() throws {
        func parseForDeletion(_ xml: String) throws -> OSSBucketVersioningStatus {
            try OSSXML.bucketVersioningStatus(from: Data(xml.utf8), forDeletion: true)
        }
        let namespace = #"xmlns="http://doc.oss-cn-hangzhou.aliyuncs.com""#
        for attributes in ["", namespace] {
            XCTAssertEqual(try parseForDeletion("<VersioningConfiguration \(attributes)/>"), .unconfigured)
            XCTAssertEqual(try parseForDeletion("""
                <VersioningConfiguration \(attributes)>
                    <Status>Enabled</Status>
                </VersioningConfiguration>
                """), .enabled)
        }
        for invalid in [
            #"<VersioningConfiguration Status="Suspended"/>"#,
            #"<VersioningConfiguration xmlns="urn:wrong"/>"#,
            #"<VersioningConfiguration xmlns="http://doc.oss-cn-hangzhou.aliyuncs.com" other="x"/>"#,
            #"<VersioningConfiguration><Status flag="on">Enabled</Status></VersioningConfiguration>"#,
            #"<VersioningConfiguration><Status xmlns="urn:other">Enabled</Status></VersioningConfiguration>"#,
            "<VersioningConfiguration><Status>enabled</Status></VersioningConfiguration>",
            "<VersioningConfiguration><Status> </Status></VersioningConfiguration>",
            "<VersioningConfiguration>Suspended</VersioningConfiguration>",
            "<VersioningConfiguration><Unknown/></VersioningConfiguration>",
        ] {
            XCTAssertThrowsError(try parseForDeletion(invalid), invalid)
        }
    }

    func testPreservesOpaqueFolderAndContinuationValues() throws {
        let xml = """
            <ListBucketResult>
                <CommonPrefixes><Prefix>&#13;folder/</Prefix></CommonPrefixes>
                <NextContinuationToken>&#x2028;token&#10;</NextContinuationToken>
            </ListBucketResult>
            """
        let listing = try OSSXML.listing(from: Data(xml.utf8))
        XCTAssertEqual(listing.folders.first?.prefix, "\rfolder/")
        XCTAssertEqual(listing.nextToken, "\u{2028}token\n")
    }

    func testListingPreservesLeadingAndTrailingSpacesInKeys() throws {
        let xml = """
            <ListBucketResult>
              <CommonPrefixes><Prefix> folder/</Prefix></CommonPrefixes>
              <Contents><Key> photo.jpg</Key><Size>1</Size><ETag>a</ETag></Contents>
              <Contents><Key>photo.jpg </Key><Size>2</Size><ETag>b</ETag></Contents>
              <IsTruncated>true</IsTruncated>
              <NextContinuationToken> token + value </NextContinuationToken>
            </ListBucketResult>
            """
        let listing = try OSSXML.listing(from: Data(xml.utf8))
        XCTAssertEqual(listing.folders.map(\.prefix), [" folder/"])
        XCTAssertEqual(listing.objects.map(\.key), [" photo.jpg", "photo.jpg "])
        XCTAssertEqual(listing.nextToken, " token + value ")
    }
}
