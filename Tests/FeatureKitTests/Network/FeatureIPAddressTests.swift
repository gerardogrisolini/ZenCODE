//
//  FeatureIPAddressTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Testing

/// Coverage for the policy-free IP address primitives shared by the network
/// features: parsing of every literal form, embedded IPv4 recognition, and the
/// public / loopback / non-public classification tables.
@Suite
struct FeatureIPAddressTests {
    // MARK: - IPv4 parsing



    @Test
    func ipv4LiteralParsesEveryAlternativeForm() {
        #expect(FeatureIPAddress.parseIPv4Literal("0177.0.0.1") == [127, 0, 0, 1])
        #expect(FeatureIPAddress.parseIPv4Literal("2130706433") == [127, 0, 0, 1])
        #expect(FeatureIPAddress.parseIPv4Literal("0x7f.1") == [127, 0, 0, 1])
        #expect(FeatureIPAddress.parseIPv4Literal("127.1") == [127, 0, 0, 1])
        #expect(FeatureIPAddress.parseIPv4Literal("0x7f000001") == [127, 0, 0, 1])
        #expect(FeatureIPAddress.parseIPv4Literal("10.0.1") == [10, 0, 0, 1])
        #expect(FeatureIPAddress.parseIPv4Literal("0xa9.0xfe.1.1") == [169, 254, 1, 1])
        #expect(FeatureIPAddress.parseIPv4Literal("93.184.216.34") == [93, 184, 216, 34])
        #expect(FeatureIPAddress.parseIPv4Literal("1.0x") == [1, 0, 0, 0])
        #expect(FeatureIPAddress.parseIPv4Literal("0") == [0, 0, 0, 0])

        for value in ["1.2.3.4.5", "256.1", "1.2.3.256", "4294967296", "08.1.1.1", "+1.1.1.1", "1.-1.1.1",
                      "0x5d27.0x7ed2", "example.123", "1..1", "", "0x1g"]
        {
            #expect(FeatureIPAddress.parseIPv4Literal(value) == nil, "\(value)")
        }
    }

    // MARK: - IPv6 parsing

    @Test
    func ipv6ParsesPlainLiteralsOnly() {
        #expect(FeatureIPAddress.parseIPv6("::1") == Array(repeating: 0, count: 15) + [1])
        #expect(FeatureIPAddress.parseIPv6("::") == Array(repeating: 0, count: 16))
        #expect(FeatureIPAddress.parseIPv6("2001:db8::1") == [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 11) + [1])
        #expect(FeatureIPAddress.parseIPv6("::ffff:10.0.0.1") == Array(repeating: 0, count: 10) + [0xff, 0xff, 10, 0, 0, 1])
        #expect(FeatureIPAddress.parseIPv6("0:0:0:0:0:0:0:1") == FeatureIPAddress.parseIPv6("::1"))

        for value in ["1:2:3", "2606:2800:220:1:248:1893:25c8:1946:ffff", "93.184.216.34", "[::1]", "", "localhost"] {
            #expect(FeatureIPAddress.parseIPv6(value) == nil, "\(value)")
        }
    }




    // MARK: - Classification

    @Test(arguments: [
        ([93, 184, 216, 34], FeatureIPAddressClassification.publicAddress),
        ([127, 0, 0, 1], .loopback),
        ([169, 254, 169, 254], .nonPublic),
    ] as [([UInt8], FeatureIPAddressClassification)])
    func ipv4Classification(octets: [UInt8], expected: FeatureIPAddressClassification) {
        #expect(FeatureIPAddress.classifyIPv4(octets) == expected)
    }

    @Test(arguments: [
        ("::1", FeatureIPAddressClassification.loopback),
        ("64:ff9b::a9fe:a9fe", .nonPublic),
        ("2001:4860:4860::8888", .publicAddress),
    ] as [(String, FeatureIPAddressClassification)])
    func ipv6Classification(literal: String, expected: FeatureIPAddressClassification) throws {
        let bytes = try #require(FeatureIPAddress.parseIPv6(literal))
        #expect(FeatureIPAddress.classifyIPv6(bytes) == expected)
    }


}
