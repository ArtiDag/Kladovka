import SwiftUI

/// Одна шкала размеров, скруглений и оттенков на всё приложение.
/// Цвет здесь — сигнал: оранжевый «обрати внимание», красный «опасно», зелёный «готово».
/// Всё обычное — белое и серебряное.
enum Theme {
    // Текст и значки на тёмном. Ниже tertiary текст уже трудно прочитать: остальное — для выключенного и украшений.
    static let text = Color.white.opacity(0.92)
    static let secondary = Color.white.opacity(0.72)
    static let tertiary = Color.white.opacity(0.56)
    static let disabled = Color.white.opacity(0.36)

    // Подложки
    static let fillFaint = Color.white.opacity(0.06)
    static let fill = Color.white.opacity(0.09)
    static let fillStrong = Color.white.opacity(0.15)

    /// Серебро: включено, выбрано, главная кнопка. Надпись на нём — тёмная.
    static let silver = Color(red: 0.84, green: 0.87, blue: 0.92)
    static let onSilver = Color(red: 0.09, green: 0.09, blue: 0.11)
    /// Приглушённый графит под белый текст: зона под файлом, номер страницы.
    static let graphite = Color(red: 0.27, green: 0.28, blue: 0.31)

    static let green = Color(red: 0.35, green: 0.85, blue: 0.5)
    /// Включённый выключатель: тот же зелёный, но глуше, чтобы колонка выключателей не кричала.
    static let switchOn = [Color(red: 0.20, green: 0.56, blue: 0.36), Color(red: 0.25, green: 0.64, blue: 0.42)]
    static let orange = Color(red: 1.0, green: 0.62, blue: 0.2)
    static let red = Color(red: 1.0, green: 0.36, blue: 0.33)
    static let spinner = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let music = Color(white: 0.92)   // если цвет обложки неизвестен

    /// Нагрузка: спокойно — зелёный, от 70 % — оранжевый, от 85 % — красный.
    static func load(_ percent: Double) -> Color {
        percent >= 85 ? red : percent >= 70 ? orange : green
    }

    /// Пять самых тяжёлых программ в мониторе. Любые два цвета различимы в том числе при нарушениях
    /// цветового зрения: проверено расчётом для каждой пары, поэтому порядок соседей не важен.
    static let apps: [Color] = [rgb(0x2AB48B), rgb(0xC5930A), rgb(0xD9366F), rgb(0x7B3FD6), rgb(0xB288DE)]
    static let otherShare = Color(white: 0.24)

    private static func rgb(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

enum TextSize {
    static let mini: CGFloat = 10      // счётчики и мелкие значки
    static let small: CGFloat = 11     // подписи
    static let body: CGFloat = 12      // строки в панели
    static let regular: CGFloat = 13   // поля ввода, настройки, заголовки разделов
    static let large: CGFloat = 15     // главное на экране: трек, пример
    static let display: CGFloat = 22   // ответ калькулятора, таймер на экране блокировки
    static let hero: CGFloat = 28      // крупные значки
}

enum Radius {
    static let small: CGFloat = 6
    static let medium: CGFloat = 10
    static let large: CGFloat = 16
    static let card: CGFloat = 22
}
