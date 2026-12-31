import Foundation

/// What an info button explains, from the very beginning: first the idea, then what the person finds or decides there. About 90 words at most, so
/// that it is read in one go (`HelpTopicTests` counts them in both languages).
struct Explanation: Equatable {
    /// One stop of the small drawing: a symbol and its name.
    struct Stop: Equatable {
        let symbol: String
        let name: String
    }
    let question: String
    let answer: String
    /// "What this page does", or what the choice beside the button means.
    let useTitle: String
    let use: String
    /// The idea as a way from the left to the right. Only where it says something the words cannot.
    var way: [Stop] = []
}

/// Everything the app explains: each page of the main window, and the few hard words in Settings, sheets and questions. The one place of these texts.
enum HelpTopic: CaseIterable {
    case home, questions, map, apps, blocking, onlineLists, profiles, rules, history, dns, system
    case encryptedLookups, withoutDecision, blocklist, addressAndPort

    init(page: MainSection) {
        self =
            switch page {
            case .home: .home
            case .alerts: .questions
            case .activity: .map
            case .apps: .apps
            case .blocklists: .blocking
            case .subscriptions: .onlineLists
            case .profiles: .profiles
            case .rules: .rules
            case .destinations: .history
            case .dns: .dns
            case .status: .system
            }
    }

    var explanation: Explanation {
        switch self {
        case .home: Self.homeText
        case .questions: Self.questionsText
        case .map: Self.mapText
        case .apps: Self.appsText
        case .blocking: Self.blockingText
        case .onlineLists: Self.onlineListsText
        case .profiles: Self.profilesText
        case .rules: Self.rulesText
        case .history: Self.historyText
        case .dns: Self.dnsText
        case .system: Self.systemText
        case .encryptedLookups: Self.encryptedLookupsText
        case .withoutDecision: Self.withoutDecisionText
        case .blocklist: Self.blocklistText
        case .addressAndPort: Self.addressAndPortText
        }
    }
}

// MARK: the pages

extension HelpTopic {
    private static func page(_ question: String, _ answer: String, use: String, way: [Explanation.Stop] = []) -> Explanation {
        Explanation(question: question, answer: answer, useTitle: tr("What this page does"), use: use, way: way)
    }

    private static var homeText: Explanation {
        page(
            tr("What is a connection?"),
            tr(
                """
                An app that needs something from the internet calls a computer somewhere else, a server. That call is a connection. Apps make many of \
                them, also while you do nothing: to look for updates, or to report how you use them.
                """),
            use: tr(
                """
                Home says whether you are protected, whether something needs you, and where your Mac connects. Click the map to look closer, or \
                “Why?” beside something that was blocked.
                """),
            way: [.init(symbol: "macwindow", name: tr("App")), .init(symbol: "server.rack", name: tr("Server"))])
    }
    private static var questionsText: Explanation {
        page(
            tr("Why am I being asked?"),
            tr(
                """
                An app wants to connect, and you have not decided about that yet. The connection waits for your answer, but not for long: after a \
                while macOS gives up, and it is blocked.
                """),
            use: tr(
                """
                Allow or block the connection here. You also say how long your answer lasts. If you are not sure, choose “Once” and block it. If \
                something stops working, allow it the next time the app asks.
                """))
    }
    private static var mapText: Explanation {
        page(
            tr("How does a connection get a place?"),
            tr(
                """
                Every server on the internet has a number, its IP address. A list on your Mac says roughly where each number is used. So a place on \
                the map is a good guess, not an exact address.
                """),
            use: tr(
                """
                The map shows where your apps connect. Choose an app or a place to see more, and to allow or block it. Your own place comes from \
                your time zone, until you set it in the map menu.
                """))
    }
    private static var appsText: Explanation {
        page(
            tr("Why do apps connect?"),
            tr(
                """
                To fetch what you asked for, to look for updates, and often to report how you use them. Small programs that belong to macOS connect \
                too, for example to set the clock.
                """),
            use: tr(
                """
                The list holds every app that used the network. Choose one to see the places it talks to. Then decide: it may connect, it may not, or \
                it has to ask you. A single place can have an answer of its own.
                """))
    }
    private static var blockingText: Explanation {
        page(
            tr("What is a blocklist?"),
            blocklistAnswer,
            use: tr(
                """
                Most ads are stopped when their name is looked up, and History shows them. Switch lists on and off, block your own sites, or \
                allow one that a page needs. An app with its own encrypted lookups can get around a list.
                """))
    }
    private static var onlineListsText: Explanation {
        page(
            tr("What is an online list?"),
            tr(
                """
                A list that someone keeps on the web, mostly of sites to block. New ad and tracking sites appear every day, so a list is only good \
                while it is fresh. OpenConnection can download it again on a schedule.
                """),
            use: tr(
                """
                It shows when each list was last updated and whether that worked. You can add a list, change its schedule or remove it. The site that \
                offers a list sees that it was downloaded, but not which sites you visit.
                """))
    }
    private static var profilesText: Explanation {
        page(
            tr("What is a profile?"),
            tr(
                """
                A set of rules with a name, for example “Work” or “Travel”. While it is on, its rules count together with all your others. In a hotel, \
                for example, you may want to allow less than at home.
                """),
            use: tr(
                """
                Make a profile here, and turn it on or off. Only one is on at a time. A profile can also turn on by itself, when your Mac joins a \
                network you linked to it.
                """))
    }
    private static var rulesText: Explanation {
        page(
            tr("What is a rule?"),
            tr(
                """
                A decision that OpenConnection remembers: which app, which place, allow or block. It counts every time, so you do not have to decide \
                again. If two rules disagree, the more exact one usually wins.
                """),
            use: tr(
                """
                Every rule is here, also those that came from your answers and from other pages. Look for one, change it or delete it. Command-Z \
                brings it back.
                """))
    }
    private static var historyText: Explanation {
        page(
            tr("What is remembered?"),
            tr(
                """
                A connection is over in a moment. So OpenConnection notes which app went where, when, and how much it sent and received. It does not \
                note what was in it. The notes stay on this Mac.
                """),
            use: tr(
                """
                It lists the places your apps connected to, and the ones that were blocked, ads too. Search or sort the list, and block a place you do \
                not like. Under Settings > History you can stop the recording or erase it.
                """))
    }
    private static var dnsText: Explanation {
        page(
            tr("What is DNS?"),
            tr(
                """
                The phone book of the internet. Computers find each other by numbers, so your Mac first looks up the number for a name. \
                Whoever runs the phone book sees each name, and names say a lot about you: your bank, your doctor, your news.
                """),
            use: tr(
                """
                It counts the names your apps look up. Most ads are stopped at that moment, and History shows them. Under Log you can allow or \
                block each name. Encryption is under Settings > DNS.
                """),
            way: [
                .init(symbol: "laptopcomputer", name: tr("Your Mac")), .init(symbol: "character.book.closed", name: tr("Phone book")),
                .init(symbol: "globe", name: tr("Website"))
            ])
    }
    private static var systemText: Explanation {
        page(
            tr("What are the parts?"),
            tr(
                """
                An ordinary app cannot see what other apps do. So OpenConnection adds three parts to macOS: one watches the connections, one looks up \
                names, and one keeps your rules. They also work while this app is closed.
                """),
            use: tr(
                """
                It shows whether each part runs, and helps when one does not. You can remove all of them here. Under “Try Your Rules” you make up a \
                connection and see what would happen to it.
                """))
    }
}

// MARK: hard words elsewhere

extension HelpTopic {
    private static var blocklistAnswer: String {
        tr(
            """
            A list of sites that show ads, follow you around the web or do harm. Other people keep such lists for everyone. When an app wants to reach \
            a site on a list, OpenConnection stops it, whichever app it is.
            """)
    }
    private static var encryptedLookupsText: Explanation {
        Explanation(
            question: tr("Why encrypt lookups?"),
            answer: tr(
                """
                Before an app opens a site, your Mac asks a DNS server for the site's address. Normally that is a postcard: the network you are in and \
                your internet provider can read it. Encryption puts it in an envelope.
                """),
            useTitle: tr("What you choose here"),
            use: tr(
                """
                The DNS server opens the envelope, so choose one you trust. HTTPS, TLS and QUIC are three kinds of envelope. If you are not sure, take \
                HTTPS. Some apps do their own lookups and do not use this.
                """))
    }
    private static var withoutDecisionText: Explanation {
        Explanation(
            question: tr("When can it not decide?"),
            answer: tr(
                """
                The background service decides about every connection in a moment. While it restarts, or when very many connections come at once, there \
                may be no answer in time. The connection cannot wait for long.
                """),
            useTitle: tr("What you choose here"),
            use: tr(
                """
                Allowing keeps you online, but something could slip through unchecked. Blocking lets nothing slip through, but the internet can stop \
                until the service is back. For most people, allowing is right.
                """))
    }
    private static var blocklistText: Explanation {
        Explanation(
            question: tr("What is a blocklist?"), answer: blocklistAnswer, useTitle: tr("What to enter here"),
            use: tr(
                """
                The web address of the list itself, not of the page that describes it. Lists made for Pi-hole and for ad blockers work. If a list \
                blocks a site you need, you can allow that site on the Blocking page.
                """))
    }
    private static var addressAndPortText: Explanation {
        Explanation(
            question: tr("What are an address and a port?"),
            answer: tr(
                """
                Every computer on the internet has a number, its IP address, like the address of a house. A port is a door in that house, and each kind \
                of traffic has its own. Websites, for example, use door 443.
                """),
            useTitle: tr("What it means for your answer"),
            use: tr(
                """
                Mostly you need neither: an answer for the site or the whole app is enough. An answer for one address can stop fitting, because large \
                sites change theirs. An answer for one port counts for that door only.
                """))
    }
}
