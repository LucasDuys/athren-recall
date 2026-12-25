import Foundation

// A mail or page that hands out a sign-in code is kept without it. A working day can be full of numbers that look the same
// (HS and procedure codes, dossiers, containers, invoices, release pincodes, tracking), so a number counts only beside
// words about signing in or confirming a person: in the same label, or alone in one of the next two.
enum SignInCode {
    // In place of the words about the code, and of the code. Core/privacy.rs withholds this line from agents and allows
    // no picture of a page that has it.
    static let marker = "Security code [not saved]"

    // Numbers after these words are goods, papers, places or software.
    private static let business = """
        eu hs gn cn kn taric tariff commodity goods goederen waren zolltarif statistical customs douane zoll procedure regeling verfahren \
        preference preferentie additional aanvullende document certificate certificaat licence license permit country land origin currency \
        valuta incoterm un unlocode location locatie port haven terminal container booking shipment zending sendung consignment tracking \
        track trace release vrijgave freigabe pickup collection afhaal abhol gate seal package packaging unit quantity tax vat btw ust \
        mwst reason error status exit response http product article artikel item sku part batch lot ean bar barcode qr zip post postal \
        postcode plz area dial promo discount voucher coupon gift korting rabatt gutschein order bestel bestelling bestellung invoice \
        factuur rechnung reference referentie referenz ref client customer klant kunden kunde debtor debiteur supplier leverancier \
        lieferant vendor company firma eori project cost kosten gl ledger grootboek sort swift bic branch source dress colour color \
        warehouse depot magazijn lager dossier file mrn lrn arn awb bl cmr declaration aangifte entry box vak feld rfc iso iec nen din \
        build version release commit issue pr ticket case page section chapter art annex kvk iban hrb tel phone fax room suite street \
        ware waar güter goed freight fracht vracht cargo load lading ladung line regel position positie duty duties heffing abgabe import \
        export einfuhr ausfuhr invoer uitvoer voyage vessel schip schiff driver truck lkw vrachtwagen dock tor deur regime eta mapping \
        containers shipments invoices orders products articles items documents declarations aangiften sendungen zendingen facturen \
        rechnungen issues commits tickets alerts report rapport bericht
        """.split(whereSeparator: \.isWhitespace).map(String.init)
    private static let isBusiness = Set(business)

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: "(?i)" + pattern) }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static func groups(_ r: NSRegularExpression, _ s: String) -> [[String]] {
        r.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } }
    }

    // Four to eight digits, also spaced or dashed and not part of a longer number, or a short mix of capitals and digits.
    private static let number = #"(?<![\w.,/-])(?<!\d )\d(?:[ -]?\d){3,7}(?![ -]?\d)(?![\w%])(?![.,/-]\d)"#
    private static let mix = #"(?-i:(?<![\w-])(?=[A-Z0-9-]{4,10}(?![\w-]))(?=[A-Z-]*\d)(?=[\d-]*[A-Z])[A-Z0-9]+(?:-[A-Z0-9]+)?(?![\w-]))"#
    // Any letters with a digit, only where the words say that the code comes now.
    private static let loose = #"(?=[a-z0-9-]{4,10}(?![\w-]))(?=[a-z-]*\d)[a-z0-9]+(?:-[a-z0-9]+)?(?![\w-])"#
    private static let codes = regex(number + "|" + mix)
    private static let told = regex(#"(?:\b(?:is|ist|lautet)|:)\s*["'“‘*]*("# + loose + ")")

    // Numbers that say what they are: dates, times, prices, amounts, and what follows a business word or "…nummer", "…code".
    private static let plain = regex([
        #"\b(?:\d{1,2}\.? )?(?:jan|feb|mar|maa|mär|apr|may|mei|mai|jun|jul|aug|sep|oct|okt|nov|dec|dez)[a-zä]*\.?,? (?:\d{1,2},? )?(?:19|20)\d\d\b"#,
        #"\b(?:0?[1-9]|[12]\d|3[01])[-/.](?:0?[1-9]|1[0-2])[-/.](?:19|20)\d\d\b|\b(?:19|20)\d\d-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])\b"#,
        #"\b\d{1,2}:\d{2}(?::\d{2})?\b|[€$£]\s?[\d.,]+|(?:©|copyright)\s*(?:19|20)\d\d"#,
        #"\b\d[\d.,]*\s?(?:kg|g|ton|cm|mm|m|km|min|minutes?|minuten|minuut|hours?|uur|stunden?|days?|dagen|tagen?|users|points|punten|pcs|pallets?|colli|eur|euro|usd|seconds?|ms|px)\b"#,
        #"\b(?:"# + business.joined(separator: "|") + #")s?\.?(?:[ -]?(?:codes?|nummer|number|no|nr|num|id|ref|reference|pincode))?\.?[\s:#=]*(?:(?:is|ist|lautet|van|for|of)\s+)?[A-Z]{0,4}\d[\dA-Z]*(?:[ .-]\d+)*"#,
        #"\b\w{2,}(?:nummer|number|nr|(?<!"# + strongWords + #")code)\.?[\s:#=]*(?:(?:is|ist|lautet)\s+)?[A-Z]{0,4}\d[\dA-Z]*(?:[ .-]\d+)*"#,
    ].joined(separator: "|"))
    // "inlogcode", "Bestätigungscode": one word, and one that is about a person.
    private static let strongWords = "verificatie|bevestigings|inlog|beveiligings|aanmeld|toegangs|activerings|bestätigungs|verifizierungs|sicherheits|anmelde|zugangs|aktivierungs|einmal|login"

    // MARK: Words about a sign-in code

    private static let signing = #"(?:sign|log)(?:ing|ging)?[ -]?in\b|get signed in|in te loggen|inloggen|aan te melden|anzumelden|einzuloggen|continue\b|door te gaan|fortzufahren|(?:verify|confirm|verifi\w+|bevestig\w*|bestätig\w*)\s+(?:your|you|uw|je|ihre?n?|sie|it's)\b|finish (?:sign|sett)ing|get started|prove (?:this|that|it)\b|complete your (?:registration|sign|log|account)"#
    // "Login code review" is about software.
    private static let noun = #"(?!\s*(?:review|path|flow|base|owner|change|clean|cover|quality|style|example|sample|snippet|search|repositor|fix|list|table|(?!expiring|using|during)\w{3,}(?:ing|tion|sis)\b)|-)"#
    private static let strong = regex([
        #"\b(?:verification|confirmation|security|log[- ]?in|sign[- ]?in|authentication|access|activation|one[- ]?time|single[- ]use|2fa|two[- ]?(?:factor|step)|2[- ]?step)\s+(?:pass)?(?:code|word|pin)s?\b"# + noun,
        #"\bpasscodes?\b|\bOTP\b|\beenmalige?\s+(?:code|wachtwoord|pincode)\b|\beinmal(?:passwort|kennwort|pin)\b|(?-i:\b[mM]?TAN\b)(?:[- ]?code)?\s*(?:is|ist|lautet|:)"#,
        #"\b(?:"# + strongWords + #")[- ]?codes?\b"# + noun,
        // "Enter this code to sign in", "the code below to continue"; not "the code 4000 to complete box 37".
        #"\b(?:this|that|the|following|one|deze|die|de|onderstaande|volgende|den|diesen|folgenden|[4-8][- ]?(?:digit|cijferige|stellige[nr]?))\s+code\b[^.!?]{0,60}(?:"# + signing + ")",
        // "Log in with this code", "Confirm your account with the code".
        #"\b(?:(?:sign|log)[- ]?in|inloggen|anmelden|(?:confirm|verify|bevestig|verifieer|bestätigen(?: sie)?)\s+(?:your|you|uw|je|ihre?n?)\b)[^.!?]{0,40}\b(?:with|using|met|mit)\s+(?:(?:this|the|your|de|deze|dem|diesem)\s+)?code\b"#,
    ].joined(separator: "|"))
    // Words that promise a code: "enter this code:", or a step only a person takes ("Reset your password"). They count for
    // a code that stands alone after them, not for a number in the same sentence, and never beside goods or papers.
    private static let promises = regex([
        #"\b(?:this|the following|following|deze|de volgende|onderstaande|diesen|den folgenden|dieser|folgenden?)\s+(?:[\w-]+\s+)?code\b|\bcode\s+below\b|\bbelow\s+code\b"#,
        #"\b(?:verify|confirm)\s+(?:it['’]?s you|(?:your|this)\s+(?:e-?mail(?:\s+address)?|identity|account|device|login|sign[- ]?in)(?=\s*(?:$|[.,:!?]|with|by|using|to\b|first|now)))|\bauthori[sz]e\s+(?:your|this|a new)\s+device|\breset(?:ting)?\s+your\s+(?:password|\[redacted\])"#,
        #"\bbevestig\s+(?:je|uw)\s+(?:e-?mail|account|identiteit|telefoon|apparaat)|\bwachtwoord\s+(?:herstellen|opnieuw)|\bbestätigen\s+sie\s+ihre?n?\s+(?:e-?mail|konto|identität|gerät)|\bpasswort\s+zurücksetzen"#,
    ].joined(separator: "|"))
    private static func isPromise(_ label: String) -> Bool {
        has(promises, label) && !label.lowercased().split { !$0.isLetter && !$0.isNumber }.contains { isBusiness.contains(String($0)) }
    }
    // "Use 482913 to verify your phone number".
    private static let used = regex(#"\b(?:use|enter|type|gebruik|voer|vul|geben sie|verwenden sie)\s+(?:(?:the |de |den )?code\s+)?(?:"# + number + "|" + mix + #")[^.!?]{0,40}(?:"# + signing + ")")
    // "Your code is", "Your Acme code:", "je code voor Acme", "Your Lumen Account code"; the word before says whose code it is.
    private static let yours = regex(#"\b(?:your|uw|je|jouw|ihre?|dein)\s+((?:[\p{L}\p{N}.&'’]+[ -]+){0,3}?)code\s*(?:is\b|ist\b|lautet\b|:|to\b|om\b|for\b|voor\b|für\b|below\b|[.!]?\s*(?:$|[-–|·]\s))"#)
    private static func isYours(_ s: String) -> Bool {
        groups(yours, s).contains { g in
            let words = g[1].split { " -".contains($0) }.map(String.init)
            guard let last = words.last else { return true }
            if words.contains(where: { isBusiness.contains($0.lowercased()) }) { return false }
            // A name is written with a capital; "your warehouse code" is not about signing in.
            let named = last.lowercased() == "account" ? words.dropLast() : words[...]
            return !named.isEmpty && named.allSatisfy { $0.first?.isUppercase == true || $0.first?.isNumber == true }
        }
    }
    private static let warns = regex(#"\b(?:never|nooit|niemals)\b|\b(?:don['’]?t|do not|will not|won['’]?t)\s+(?:share|ask|give|tell|forward)|\b(?:deel|delen|vragen|vraagt|geef)\b.{0,40}\b(?:niet|geen)\b|\bnicht\b.{0,30}\b(?:weiter|teilen|fragen)|\b(?:weiter|teilen)\w*\b.{0,20}\bnicht\b"#)

    private static func masked(_ s: String) -> String {
        plain.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ~ ")
    }
    // The label's sentences about a sign-in code. "Never share your verification code" hands none out.
    private static func about(_ label: String) -> String? {
        var said = [String](), rest = label[...]
        while let end = rest.range(of: #"[.!?]\s+"#, options: .regularExpression) { said.append(String(rest[..<end.upperBound])); rest = rest[end.upperBound...] }
        said.append(String(rest))
        let speaking = said.filter { s in
            (has(strong, s) || has(used, s) || isYours(s)) && (!has(warns, s) || !groups(codes, masked(s)).isEmpty)
        }
        return speaking.isEmpty ? nil : speaking.joined(separator: " ")
    }

    // A mail that is only about signing in: short, with such a word in it and nothing of the working day. "Confirm" is no
    // such word: "Can you confirm 84713000?" is a colleague. Nor are "verify 847130" and "Die Anmeldung 739152".
    private static let personal = regex(#"\b(?:(?:sign|log)(?:ing|ging)?[- ]?(?:ing )?(?:in|up)\b|login|passcode|otp|password|verification|verify (?:your|it['’]?s|that it)\b|authenti\w+|authori[sz]e (?:your|this) (?:device|login|sign)|activate your|recovery|inlog\w*|wachtwoord|kennwort|passwort|anmelde(?:n|code)\b|anmeldung bei\b|zur anmeldung (?!\d)|(?:it is|it was|it's|that you are) you\b|dat (?:jij|u) het bent|dass sie es sind)"#)
    // Eight digits can be a goods code or a file number, four a procedure: without words about the code itself they stay.
    private static let likely = regex(#"^(?:\d(?:[ -]?\d){4,6}|(?=.*[A-Za-z]).*)$"#)
    private static func isOnlyPersonal(_ labels: [String]) -> Bool {
        let all = labels.joined(separator: " ")
        return all.count <= 1200 && (has(personal, all) || labels.contains { $0.lowercased() == "verify" }) && !all.lowercased().split { !$0.isLetter }.contains { isBusiness.contains(String($0)) }
    }

    // MARK: The code

    // The codes a label about signing in has itself.
    private static func inside(_ label: String) -> [String] {
        let clear = masked(label)
        return groups(codes, clear).map { $0[0] } + groups(told, clear).map { $0[1] }
    }
    private static let alone = regex(#"^[\W_]*(?:(?:(?:your|the|uw|je|ihr|de|der)\s+)?(?:code|pin|otp|passcode)\s*(?:is|ist|lautet)?\s*[:=]?\s*)?[\W_]*("# + number + "|" + mix + "|" + loose + #"|(?-i:[A-Z0-9]{3}-[A-Z0-9]{3})|(?=[a-z-]*-\d)[a-z]{3,12}(?:-[a-z]{3,12}){0,2}-\d{2,6})[\W_]*$"#)
    // "Never share this code with anyone: 739152".
    private static let after = regex(#":\s*["'“‘*]*("# + number + "|" + mix + #")[\W_]*$"#)
    private static let piece = regex(#"^\W*\d{1,4}\W*$"#)

    // The labels without the code, and the title without it, or nil when the title may stay as it is.
    static func without(_ labels: [String], title: String, mail: Bool = false) -> (labels: [String], found: Bool, title: Bool) {
        var gone = Set<Int>(), found = [String]()
        // The code of the words at `i`, alone in one of the next `reach` labels: whole, or one part of it in each.
        func next(_ i: Int, _ reach: Int) -> Bool {
            for j in labels.indices where j > i && j <= i + reach && labels[j] != marker {
                if let whole = groups(alone, labels[j]).first { found.append(whole[1]); gone.insert(j); return true }
                let parts = labels[j...].prefix(8).prefix { has(piece, $0) }
                let digits = parts.joined().filter(\.isNumber)
                if parts.count > 1, (4...8).contains(digits.count) { found.append(digits); gone.formUnion(parts.indices); return true }
            }
            return false
        }
        var subject = title.isEmpty ? nil : about(title)
        for (i, label) in labels.enumerated() where label != marker {
            guard let said = about(label) else {
                guard isPromise(label) else { continue }
                if let own = groups(after, masked(label)).first { found.append(own[1]); gone.insert(i) } else if next(i, 2) { gone.insert(i) }
                continue
            }
            let own = inside(said)
            if !own.isEmpty { found += own; gone.insert(i) } else if next(i, 2) { gone.insert(i) } else if i < 2 { subject = label }
        }
        var named = subject != nil && !title.isEmpty && !inside(about(title) ?? "").isEmpty
        if named { found += inside(about(title)!) }
        // A subject about a sign-in code: the first code that stands alone is it, however far down.
        if found.isEmpty, subject != nil { _ = next(-1, labels.count) }
        // "Your code is in the subject."
        if found.isEmpty, labels.contains(where: { about($0) != nil && $0.range(of: #"\b(subject|onderwerp|betreff)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }) {
            found = inside(title); named = !found.isEmpty
        }
        if found.isEmpty, mail, isOnlyPersonal(labels + [title]) {
            let own = labels.map { l in l == marker ? [] : (groups(codes, masked(l)).map { $0[0] } + groups(alone, l).map { $0[1] }).filter { has(likely, $0) } }
            let all = Set(own.joined()).union(inside(title).filter { has(likely, $0) })
            // One code, perhaps written twice. A list of numbers is something else.
            if (1...2).contains(Set(all.map { $0.filter { $0.isLetter || $0.isNumber } }).count) {
                found = Array(all); gone.formUnion(labels.indices.filter { !own[$0].isEmpty }); named = inside(title).contains { has(likely, $0) }
            }
        }
        guard !found.isEmpty else { return (labels, false, false) }
        // The same code elsewhere, also spaced, dashed or in a link.
        let again = Set(found.map { $0.filter { $0.isLetter || $0.isNumber } }).filter { $0.count >= 4 }.map { code in
            regex(#"(?<![\p{L}\p{N}])"# + code.map { String($0) }.joined(separator: #"[\s-]{0,2}"#) + #"(?![\p{L}\p{N}])"#)
        }
        let kept = labels.enumerated().map { i, label -> String in
            if gone.contains(i) { return marker }
            return again.reduce(label) { $1.stringByReplacingMatches(in: $0, range: NSRange($0.startIndex..., in: $0), withTemplate: "[not saved]") }
        }
        return (kept, true, named || again.contains { has($0, title) })
    }

    // MARK: A stored text

    // The marker stands on a line of its own: what an agent may not read of a page is decided by line.
    static func text(_ labels: [String]) -> String {
        let labels = labels.reduce(into: [String]()) { if $1 != marker || $0.last != marker { $0.append($1) } }
        return labels.enumerated().map { i, label in
            i == 0 ? label : (label == marker || labels[i - 1] == marker ? "\n" : " · ") + label
        }.joined()
    }
    static func labels(_ text: String) -> [String] {
        text.components(separatedBy: "\n").flatMap { $0.components(separatedBy: " · ") }
    }

    // What may be kept of a read, before anything stores or points at it. `after`: what the last read of the same page
    // kept. Its last words can be about the code that this one starts with.
    static func fit(_ e: Entry, after: String = "") -> Entry {
        guard e.source == "screen", !Foreground.terminal(named: e.app) else { return e }
        var e = e
        let paged = ["mail", "page", "post", "focus"].contains(e.kind) && !e.text.isEmpty
        let tail = after.isEmpty ? [] : Array(labels(after).suffix(2))
        // Read on its own already: only words about a code just above can change what this one means.
        if !after.isEmpty, !tail.contains(where: { about($0) != nil || isPromise($0) }) { return e }
        let clean = without(tail + (paged ? labels(e.text) : []), title: e.title, mail: e.kind == "mail")
        if paged, clean.found {
            let kept = Array(clean.labels.dropFirst(tail.count))
            // A code in the title alone still leaves a page that says so, and no picture.
            e.text = text(kept.contains(marker) ? kept : [marker] + kept)
        }
        if clean.title {
            let hidden = e.privateWindow
            e.title = URL(string: e.url)?.host ?? e.app
            // The title was what said so.
            if hidden, !e.privateWindow { e.title += " — Private Browsing" }
        }
        return e
    }
}
