struct DashboardSamples {
    let nodeName: String
    let endpoint: String
    let downloadMbps: String
    let uploadMbps: String
    let idleLatency: String
    let loadedLatency: String
    let latencyIncrease: String
    let sites: [SiteRowSample]

    static let design = DashboardSamples(
        nodeName: "东京节点 · VLESS Reality",
        endpoint: "speed.cloudflare.com",
        downloadMbps: "12.0",
        uploadMbps: "11",
        idleLatency: "130",
        loadedLatency: "213",
        latencyIncrease: "+83 ms",
        sites: [
            SiteRowSample(site: .google, firstByte: "248 ms", pageTime: "610 ms", successes: "5/5", status: .returned),
            SiteRowSample(site: .chatGPT, firstByte: "416 ms", pageTime: "820 ms", successes: "5/5", status: .returned),
            SiteRowSample(site: .claude, firstByte: "382 ms", pageTime: "—", successes: "0/5", status: .verification)
        ]
    )
}

struct SiteRowSample: Identifiable {
    enum Site: String, Hashable {
        case google = "Google"
        case chatGPT = "ChatGPT"
        case claude = "Claude"
    }

    enum Status: String {
        case returned = "首页已返回"
        case verification = "要求验证"
    }

    let site: Site
    let firstByte: String
    let pageTime: String
    let successes: String
    let status: Status

    var id: Site { site }
}
