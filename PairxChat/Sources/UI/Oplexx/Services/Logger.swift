import os

enum Log {
    static let api      = Logger(subsystem: "org.example.zeyt.chat", category: "APIClient")
    static let auth     = Logger(subsystem: "org.example.zeyt.chat", category: "Auth")
    static let ws       = Logger(subsystem: "org.example.zeyt.chat", category: "WebSocket")
    static let cache    = Logger(subsystem: "org.example.zeyt.chat", category: "DataCache")
    static let image    = Logger(subsystem: "org.example.zeyt.chat", category: "ImageCache")
    static let chat     = Logger(subsystem: "org.example.zeyt.chat", category: "Chat")
    static let groups   = Logger(subsystem: "org.example.zeyt.chat", category: "Groups")
    static let profile  = Logger(subsystem: "org.example.zeyt.chat", category: "Profile")
    static let app      = Logger(subsystem: "org.example.zeyt.chat", category: "AppState")
    static let schedule = Logger(subsystem: "org.example.zeyt.chat", category: "Schedule")
    static let friends  = Logger(subsystem: "org.example.zeyt.chat", category: "Friends")
    static let voice   = Logger(subsystem: "org.example.zeyt.chat", category: "Voice")
    static let network = Logger(subsystem: "org.example.zeyt.chat", category: "Network")
}
