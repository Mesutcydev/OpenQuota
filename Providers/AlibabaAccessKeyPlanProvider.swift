import Foundation
import CryptoKit
import Security

/// Alibaba Cloud Model Studio's Token Plan (the `sk-sp-` keys that serve
/// `token-plan.<region>.maas.aliyuncs.com`).
///
/// Alibaba only tells its console's gateway about the plan's quota windows —
/// the plan's inference key is refused there, and the model host has no
/// usage path. So this reads the same two-step API Alibaba's own `bl` CLI
/// does:
///
///   1. Mint a short-lived console token from the account's AccessKey,
///      an ACS3-HMAC-SHA256-signed RPC against
///      `modelstudio.<region>.aliyuncs.com/modelstudio/cli/generateAccessToken`.
///   2. POST the plan's usage API to the console gateway with that token,
///      which answers `per5HourPercentage` / `per1WeekPercentage` /
///      `per1MonthPercentage` windows (share used, 0–1) with reset times.
///
/// The AccessKey is sent nowhere but the mint host. The gateway is not
/// publicly documented, so parsing is deliberately lenient — only the
/// personal plan's API is known.
struct AlibabaAccessKeyPlanProvider: UsageProvider {
    let descriptor = ProviderDescriptor(
        id: "alibaba-token-plan-key",
        name: "Alibaba Token Plan (AccessKey)",
        subtitle: "Credit windows (5-hour, weekly, monthly)",
        symbol: "a.square.fill",
        tintHex: "FF6A00",
        tintHexDark: "FF8A3D",
        credentialTitle: "AccessKey ID",
        credentialHint: "LTAI… (Alibaba Cloud AccessKey ID)",
        keyPrefix: "LTAI",
        extraField: ExtraFieldSpec(
            label: "AccessKey Secret",
            placeholder: "Alibaba Cloud AccessKey Secret",
            isSecret: true),
        category: .plan,
        docsURL: URL(string: "https://www.alibabacloud.com/help/en/model-studio/token-plan-usage-quota"),
        caveat: "Reads the plan's windows from Alibaba's console gateway with "
              + "your AccessKey — the same route the `bl` CLI uses. The plan's "
              + "own `sk-sp-` key cannot read quota, so it is not what you paste "
              + "here. A RAM user's AccessKey needs AliyunTokenPlanReadOnlyAccess "
              + "and AliyunBSSReadOnlyAccess, plus plan permission on Model "
              + "Studio's Account Management page.")

    struct Site {
        let region: String
        let mint: String      // host that mints the console token
        let gateway: String   // console gateway that holds the usage API
        let action: String    // the gateway action wrapping it
    }

    /// International first: probing order only decides which region answers
    /// first when an account happens to hold plans on both.
    private static let sites = [
        Site(region: "ap-southeast-1",
             mint: "modelstudio.ap-southeast-1.aliyuncs.com",
             gateway: "bailian-singapore-cs.alibabacloud.com",
             action: "IntlBroadScopeAspnGateway"),
        Site(region: "cn-beijing",
             mint: "modelstudio.cn-beijing.aliyuncs.com",
             gateway: "bailian-cs.console.aliyun.com",
             action: "BroadScopeAspnGateway"),
    ]

    private static let acsPath = "/modelstudio/cli/generateAccessToken"
    private static let acsAction = "GenerateCLIAccessToken"
    private static let acsVersion = "2026-02-10"
    private static let usageAPI = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage"
    private static let ramHint = "This AccessKey is not authorised for the Token "
        + "Plan. From the main account: grant the AliyunTokenPlanReadOnlyAccess "
        + "and AliyunBSSReadOnlyAccess system policies in RAM, and give this "
        + "user the Administrator or Subscription plan permission on the "
        + "Account Management page of the Model Studio console. Or use the "
        + "main account's own AccessKey."

    func fetch(key: String, extra: String?) async throws -> ProviderReading {
        let accessKeyID = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (extra ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessKeyID.isEmpty, !secret.isEmpty else {
            throw ProviderError.message(
                "Enter the AccessKey ID and the AccessKey Secret from the "
                + "Alibaba Cloud console (not the plan's `sk-sp-` key).")
        }
        // One AccessKey belongs to one account, but we do not know up front
        // which site its Token Plan lives on — ask both, first data wins.
        var firstError: Error?
        for site in Self.sites {
            do {
                return try await Self.reading(ak: accessKeyID, sk: secret, site: site)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? ProviderError.decoding
    }

    static func reading(ak: String, sk: String, site: Site) async throws -> ProviderReading {
        let token = try await mintToken(ak: ak, sk: sk, site: site)
        let windows = try await usageWindows(token: token, site: site)
        guard !windows.isEmpty else {
            throw ProviderError.message(
                "Alibaba's console answered no quota windows for "
                + "\(site.region). Is a Token Plan active on this account?")
        }

        var metrics: [UsageMetric] = []
        for window in windows {
            metrics.append(UsageMetric(
                id: "window-\(window.id)",
                title: window.title,
                used: window.usedPercent,
                limit: 100,
                remaining: max(100 - window.usedPercent, 0),
                unit: .percent,
                resetsAt: window.resetsAt,
                caption: "credits used",
                isHeadline: metrics.isEmpty))
        }
        return ProviderReading(label: "Token Plan", metrics: metrics)
    }

    // MARK: - Console token (ACS3-HMAC-SHA256 signed RPC)

    /// Signs and sends the control-plane RPC that mints a console token.
    /// The signature shape follows Alibaba's own client: sorted signed
    /// headers including `host` and `content-type`, no query, empty body.
    static func mintToken(
        ak: String, sk: String, site: Site, now: Date = Date()
    ) async throws -> String {
        let payloadHash = sha256Hex(Data())
        let headers = acs3Headers(
            ak: ak, sk: sk, host: site.mint, path: acsPath,
            action: acsAction, version: acsVersion,
            payloadHash: payloadHash, now: now, nonce: nonce())

        let url = URL(string: "https://" + site.mint + acsPath)!
        let (data, response) = try await post(
            url: url, headers: headers, body: Data(),
            contentType: "application/json")

        let object = JSON.object(data)
        if let token = JSON.string(object, "cliAccessToken"), !token.isEmpty,
           response.statusCode < 300 {
            return token
        }
        let code = JSON.string(object, "Code") ?? ""
        let message = JSON.string(object, "Message") ?? ""
        if !code.isEmpty || !message.isEmpty {
            let detail = [code, message].filter { !$0.isEmpty }.joined(separator: " ")
            throw ProviderError.message(
                "Alibaba Cloud rejected the AccessKey (\(detail)). Check the "
                + "AccessKey ID and Secret, and that the account may use "
                + "Model Studio.")
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            throw ProviderError.unauthorized
        }
        throw ProviderError.server(response.statusCode, HTTP.apiMessage(from: data))
    }

    /// The ACS3 canonical request, matching Alibaba's own client exactly:
    /// each signed header as `name:value\n`, then — as their client builds
    /// it — an empty line before the signed-names list.
    static func acs3Headers(
        ak: String, sk: String, host: String, path: String, action: String,
        version: String, payloadHash: String, now: Date, nonce: String
    ) -> [String: String] {
        var headers = [
            "content-type": "application/json",
            "x-acs-action": action,
            "x-acs-version": version,
            "x-acs-date": acsDateFormatter.string(from: now),
            "x-acs-signature-nonce": nonce,
            "x-acs-content-sha256": payloadHash,
        ]
        let names = (["host"] + headers.keys.map { $0 }).sorted()
        var headerBlock = ""
        for name in names {
            let value = name == "host" ? host : headers[name] ?? ""
            headerBlock += "\(name):\(value)\n"
        }
        let signed = names.joined(separator: ";")
        let canonical = "POST\n\(path)\n\n\(headerBlock)\n\(signed)\n\(payloadHash)"
        let toSign = "ACS3-HMAC-SHA256\n" + sha256Hex(Data(canonical.utf8))
        let key = SymmetricKey(data: Data(sk.utf8))
        let signature = Data(HMAC<SHA256>.authenticationCode(
            for: Data(toSign.utf8), using: key)).hexString
        headers["Authorization"] =
            "ACS3-HMAC-SHA256 Credential=\(ak),SignedHeaders=\(signed),Signature=\(signature)"
        return headers
    }

    // MARK: - Console gateway usage call

    static func usageWindows(token: String, site: Site) async throws -> [Window] {
        let encodedAPI = formEncode(usageAPI)
        let url = URL(string:
            "https://\(site.gateway)/cli/api.json"
            + "?action=\(site.action)&product=sfm_bailian&api=\(encodedAPI)")!

        let paramsObject: [String: Any] = [
            "Api": usageAPI,
            "V": "1.0",
            "Data": ["cornerstoneParam": [
                "protocol": "V2",
                "console": "ONE_CONSOLE",
                "productCode": "p_efm",
                "switchUserType": 3,
                "consoleSite": "BAILIAN_ALIYUN",
            ]],
        ]
        let paramsJSON = try JSONSerialization.data(withJSONObject: paramsObject)
        let params = String(data: paramsJSON, encoding: .utf8) ?? "{}"
        let form = "params=\(formEncode(params))&region=\(formEncode(site.region))"

        let (data, response) = try await post(
            url: url,
            headers: ["Authorization": "Bearer \(token)", "Accept": "*/*"],
            body: Data(form.utf8),
            contentType: "application/x-www-form-urlencoded")
        if response.statusCode >= 300 {
            throw ProviderError.server(
                response.statusCode, HTTP.apiMessage(from: data))
        }

        guard let envelope = JSON.object(data) else { throw ProviderError.decoding }
        let payload = (envelope["data"] as? [String: Any]) ?? envelope
        if let success = payload["success"] as? Bool, !success {
            let code = flatString(payload["errorCode"])
            let message = flatString(payload["errorMsg"])
            if code.contains("NotLogined") {
                throw ProviderError.message(
                    "Alibaba's console rejected the console token for this "
                    + "AccessKey. Check the AccessKey ID and Secret.")
            }
            if code.contains("NotAuthorised") || code.contains("NotAuthorized") {
                throw ProviderError.message(ramHint)
            }
            if !code.isEmpty || !message.isEmpty {
                let detail = [code, message].filter { !$0.isEmpty }.joined(separator: " ")
                throw ProviderError.message("Alibaba Cloud's console: \(detail)")
            }
            throw ProviderError.decoding
        }

        // The reply holds the business data in nested `data` envelopes, one
        // less in some replies — unwrap whichever shape arrives.
        var node: Any = payload["DataV2"] ?? payload
        for _ in 0..<2 {
            guard let inner = node as? [String: Any],
                  let child = inner["data"], child is [String: Any]
            else { break }
            node = child
        }
        return windows(from: node as? [String: Any])
    }

    // MARK: - Window parsing

    struct Window {
        let id: String
        let title: String
        let usedPercent: Double
        let resetsAt: Date?
    }

    /// Reads `per<N><Unit>Percentage` / `ResetTime` pairs as windows,
    /// shortest first. A pair with no percentage is left out (it may be
    /// unlimited).
    static func windows(from object: [String: Any]?) -> [Window] {
        guard let object else { return [] }
        var collected: [String: (n: Int, unit: String, used: Double?, reset: Any?)] = [:]
        for (key, value) in object {
            guard let field = windowField(key) else { continue }
            let id = "\(field.n)-\(field.unit)"
            var entry = collected[id] ?? (field.n, field.unit, nil, nil)
            switch field.kind {
            case "Percentage": entry.used = JSON.number(value)
            case "ResetTime": entry.reset = value
            default: break
            }
            collected[id] = entry
        }

        let spanHours = ["Hour": 1.0, "Day": 24.0, "Week": 168.0, "Month": 720.0]
        return collected.values
            .filter { $0.used != nil }
            .sorted { spanHours[$0.unit]! * Double($0.n) < spanHours[$1.unit]! * Double($1.n) }
            .map { entry in
                let id = "\(entry.n)\(entry.unit.prefix(1))"
                return Window(
                    id: id,
                    title: title(n: entry.n, unit: entry.unit),
                    usedPercent: (entry.used ?? 0) * 100,
                    resetsAt: JSON.date(entry.reset))
            }
    }

    static func title(n: Int, unit: String) -> String {
        switch (n, unit) {
        case (5, "Hour"): return "5-hour window"
        case (1, "Week"): return "Weekly window"
        case (1, "Month"): return "Monthly window"
        case (1, "Hour"): return "Hourly window"
        case (1, "Day"): return "Daily window"
        default: return "\(n)-\(unit.lowercased()) window"
        }
    }

    /// Matches `per(\d+)(Hour|Day|Week|Month)(Percentage|ResetTime)`.
    static func windowField(_ key: String) -> (n: Int, unit: String, kind: String)? {
        guard key.hasPrefix("per") else { return nil }
        for unit in ["Hour", "Day", "Week", "Month"] {
            guard let unitRange = key.range(of: unit, options: .backwards) else { continue }
            let kind = String(key[unitRange.upperBound...])
            guard kind == "Percentage" || kind == "ResetTime" else { return nil }
            let digitsStart = key.index(key.startIndex, offsetBy: 3)
            guard let n = Int(key[digitsStart..<unitRange.lowerBound]) else { return nil }
            return (n, unit, kind)
        }
        return nil
    }

    // MARK: - HTTP

    private static func post(
        url: URL, headers: [String: String], body: Data, contentType: String
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        do {
            let (data, response) = try await HTTP.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ProviderError.decoding }
            return (data, http)
        } catch let error as ProviderError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw ProviderError.transport("Provider timed out.")
            case .notConnectedToInternet: throw ProviderError.transport("No internet connection.")
            case .cannotFindHost, .cannotConnectToHost:
                throw ProviderError.transport("Could not reach the provider.")
            default: throw ProviderError.transport(error.localizedDescription)
            }
        }
    }

    // MARK: - Helpers

    /// `application/x-www-form-urlencoded` with the full RFC 3986 reserved
    /// set escaped — stricter than strictly required, never ambiguous.
    static func formEncode(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    static func sha256Hex(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).map { String(format: "%02x", $0) }.joined()
    }

    static func nonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static let acsDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter
    }()

    /// Console envelopes carry values as JSON RawMessage — a string, a
    /// number, or an object; flatten whichever arrives.
    private static func flatString(_ value: Any?) -> String {
        switch value {
        case let string as String:
            return string.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        case let number as NSNumber:
            return number.stringValue
        case let object as [String: Any]:
            return (object["code"] as? String)
                ?? (object["message"] as? String)
                ?? (object["msg"] as? String)
                ?? ""
        default:
            return ""
        }
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
