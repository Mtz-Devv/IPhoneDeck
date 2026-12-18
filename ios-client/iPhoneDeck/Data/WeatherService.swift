import Foundation

struct HourlyWeatherPoint: Sendable, Equatable, Identifiable {
    var id: String { hourLabel }
    let hourLabel: String
    let tempC: Int
    let symbolName: String
}

struct WeatherSnapshot: Sendable, Equatable {
    let temperatureC: Int
    let conditionLabel: String
    let symbolName: String
    let cityName: String
    let hourlyForecast: [HourlyWeatherPoint]
    let isLoaded: Bool

    static let placeholder = WeatherSnapshot(
        temperatureC: 0,
        conditionLabel: "Cargando clima...",
        symbolName: "cloud.sun.fill",
        cityName: "Ubicación",
        hourlyForecast: [],
        isLoaded: false
    )
}

/// Fetches local weather over HTTPS via GeoJS (IP geolocation) + Open-Meteo (zero API keys, zero third-party SDKs).
actor WeatherService {
    private struct GeoResponse: Decodable {
        let latitude: String?
        let longitude: String?
        let city: String?
    }

    private struct OpenMeteoResponse: Decodable {
        struct CurrentWeather: Decodable {
            let temperature: Double
            let weathercode: Int
            let is_day: Int?
        }
        struct HourlyWeather: Decodable {
            let time: [String]
            let temperature_2m: [Double]
            let weathercode: [Int]
        }
        let current_weather: CurrentWeather?
        let hourly: HourlyWeather?
    }

    func fetchWeather() async -> WeatherSnapshot? {
        guard let geoURL = URL(string: "https://get.geojs.io/v1/ip/geo.json"),
              let (geoData, _) = try? await URLSession.shared.data(from: geoURL),
              let geo = try? JSONDecoder().decode(GeoResponse.self, from: geoData),
              let latStr = geo.latitude, let lonStr = geo.longitude,
              let lat = Double(latStr), let lon = Double(lonStr) else {
            return nil
        }

        let city = geo.city ?? "Tu ciudad"
        let meteoStr = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current_weather=true&hourly=temperature_2m,weathercode&forecast_days=2&timezone=auto"
        guard let meteoURL = URL(string: meteoStr),
              let (meteoData, _) = try? await URLSession.shared.data(from: meteoURL),
              let meteo = try? JSONDecoder().decode(OpenMeteoResponse.self, from: meteoData),
              let current = meteo.current_weather else {
            return nil
        }

        let isDay = (current.is_day ?? 1) == 1
        let (label, symbol) = Self.describeWMO(code: current.weathercode, isDay: isDay)

        var forecast: [HourlyWeatherPoint] = []
        if let hourly = meteo.hourly {
            let currentHourPrefix = Self.currentHourISO()
            let startIdx = hourly.time.firstIndex(where: { $0 >= currentHourPrefix }) ?? 0
            for offset in 1...4 {
                let idx = startIdx + offset
                guard idx < hourly.time.count,
                      idx < hourly.temperature_2m.count,
                      idx < hourly.weathercode.count else { break }
                let rawTime = hourly.time[idx]
                let hourStr = String(rawTime.suffix(5).prefix(2)) + "h"
                let (_, sym) = Self.describeWMO(code: hourly.weathercode[idx], isDay: true)
                forecast.append(HourlyWeatherPoint(
                    hourLabel: hourStr,
                    tempC: Int(hourly.temperature_2m[idx].rounded()),
                    symbolName: sym
                ))
            }
        }

        return WeatherSnapshot(
            temperatureC: Int(current.temperature.rounded()),
            conditionLabel: label,
            symbolName: symbol,
            cityName: city,
            hourlyForecast: forecast,
            isLoaded: true
        )
    }

    private static func currentHourISO() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:00"
        return formatter.string(from: Date())
    }

    private static func describeWMO(code: Int, isDay: Bool) -> (String, String) {
        switch code {
        case 0:
            return ("Despejado", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1, 2:
            return ("Parcialmente nublado", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3:
            return ("Nublado", "cloud.fill")
        case 45, 48:
            return ("Niebla", "cloud.fog.fill")
        case 51, 53, 55, 61, 63, 65, 80, 81, 82:
            return ("Lluvia", "cloud.rain.fill")
        case 71, 73, 75, 85, 86:
            return ("Nieve", "cloud.snow.fill")
        case 95, 96, 99:
            return ("Tormenta", "cloud.bolt.rain.fill")
        default:
            return ("Templado", "cloud.sun.fill")
        }
    }
}
