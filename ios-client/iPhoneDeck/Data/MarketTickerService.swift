import Foundation

struct MarketQuote: Sendable, Equatable, Identifiable {
    var id: String { symbol }
    let symbol: String
    let priceUsd: Double
    let change24h: Double
}

/// Fetches live crypto quotes from CoinGecko's public HTTPS API without API keys or external libraries.
actor MarketTickerService {
    private struct CoinQuote: Decodable {
        let usd: Double
        let usd_24h_change: Double?
    }

    func fetchQuotes() async -> [MarketQuote] {
        let urlStr = "https://api.coingecko.com/api/v3/simple/price?ids=bitcoin,ethereum,solana,binancecoin,ripple&vs_currencies=usd&include_24hr_change=true"
        guard let url = URL(string: urlStr),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let decoded = try? JSONDecoder().decode([String: CoinQuote].self, from: data) else {
            return []
        }

        let order: [(id: String, symbol: String)] = [
            ("bitcoin", "BTC"),
            ("ethereum", "ETH"),
            ("solana", "SOL"),
            ("binancecoin", "BNB"),
            ("ripple", "XRP")
        ]

        return order.compactMap { entry in
            guard let quote = decoded[entry.id] else { return nil }
            return MarketQuote(
                symbol: entry.symbol,
                priceUsd: quote.usd,
                change24h: quote.usd_24h_change ?? 0.0
            )
        }
    }
}
