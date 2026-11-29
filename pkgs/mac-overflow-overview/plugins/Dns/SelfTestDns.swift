import AppKit
import Foundation
import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in dnsSwitchRules(&test) },
        { test in dnsSlotRules(&test) },
    ]
}

private func dnsSwitchRules(_ test: inout SelfTest) {
    test.check(
        DnsControl.classify(getDnsServersOutput: "There aren't any DNS Servers set on Wi-Fi.\n") == .provider(.dhcp),
        "unset manual servers classify as DHCP (manual解除状態)"
    )
    test.check(
        DnsControl.classify(getDnsServersOutput: DnsProvider.cloudflare.servers.joined(separator: "\n")) == .provider(.cloudflare),
        "the exact Cloudflare set classifies as Cloudflare"
    )
    test.check(
        DnsControl.classify(getDnsServersOutput: DnsProvider.google.servers.reversed().joined(separator: "\n")) == .provider(.google),
        "classification is order-insensitive"
    )
    test.check(
        DnsControl.classify(getDnsServersOutput: "1.1.1.1\n9.9.9.9") == .custom,
        "unknown server sets classify as custom instead of guessing"
    )
    test.check(
        DnsControl.classify(getDnsServersOutput: "") == .custom,
        "failed/empty reads classify as custom rather than DHCP"
    )
    test.check(
        DnsControl.setDnsServersArguments(provider: .dhcp) == ["-setdnsservers", "Wi-Fi", "empty"],
        "DHCP clears manual servers via empty"
    )
    test.check(
        Array(DnsControl.setDnsServersArguments(provider: .cloudflare).dropFirst(2)) == DnsProvider.cloudflare.servers,
        "providers pass their full v4+v6 server list to networksetup"
    )
    test.check(
        DnsProvider.dhcp.servers.isEmpty && !DnsProvider.cloudflare.servers.isEmpty,
        "DHCP carries no manual servers while providers do"
    )
    test.check(
        DnsLatency.parseDigQueryTime(";; Query time: 26 msec\n;; SERVER: 1.1.1.1#53(1.1.1.1)") == 26,
        "dig +stats query time parsing takes the first msec value"
    )
    test.check(
        DnsLatency.parseDigQueryTime(";; communications error to 1.2.3.4#53: connection refused") == nil,
        "dig failures yield no sample instead of a bogus zero"
    )
    let scutilFixture = """
    DNS configuration

    resolver #1
      search domain[0] : tail123456.ts.net
      nameserver[0] : 100.100.100.100
      nameserver[1] : fd7a:115c:a1e0::53
      if_index : 19 (utun4)

    resolver #2
      nameserver[0] : 2001:db8:50c4:7500:3ae0:8eff:fe5b:c7e
      nameserver[1] : 192.168.1.1
      if_index : 11 (en0)
    """
    test.check(
        DnsLatency.systemResolverServers(scutilDnsOutput: scutilFixture)
            == ["2001:db8:50c4:7500:3ae0:8eff:fe5b:c7e", "192.168.1.1"],
        "system resolvers exclude Tailscale MagicDNS and keep scutil order"
    )
    test.check(
        DnsLatency.measurementTarget(provider: .dhcp, systemResolvers: ["192.168.1.1"]) == "192.168.1.1"
            && DnsLatency.measurementTarget(provider: .cloudflare, systemResolvers: ["192.168.1.1"]) == "1.1.1.1"
            && DnsLatency.measurementTarget(provider: .dhcp, systemResolvers: []) == nil,
        "latency targets: providers hit their primary server, DHCP hits the live system resolver"
    )
    test.check(
        DnsLatency.bestSample(of: [12, nil, 9, 30]) == 9
            && DnsLatency.bestSample(of: [nil, nil]) == nil
            && DnsLatency.bestSample(of: []) == nil,
        "the latency of a provider is the minimum of its dig samples, and no sample means no value"
    )
    test.check(
        DnsAssets.cloudflareIcon != nil && DnsAssets.googleIcon != nil,
        "the DNS provider SVGs decode from the Nix-generated asset table"
    )
    test.check(
        (DnsAssets.cloudflareIcon?.size.width ?? 0) > 1 && (DnsAssets.googleIcon?.size.width ?? 0) > 1,
        "DNS provider marks embed at real intrinsic sizes too"
    )
}

private func dnsSlotRules(_ test: inout SelfTest) {
    let feature = Feature(context: BarContext(settings: .fixture([:], plugin: "dns")))
    test.check(
        feature.makeItem(for: .heading) != nil
            && feature.makeItem(for: .section) != nil
            && feature.makeItem(for: .leading) == nil,
        "the DNS plugin supplies a popup heading and section and nothing for the strip"
    )
}
