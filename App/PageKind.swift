import Foundation

// What sort of page an address and a title show: a post, a video, a changelog. "That video from yesterday" names nothing
// else, so the sort is the evidence. `needles` go to the store, which reads every page of the named time and returns the
// ones that hold one; `sorts` then decides on the same entry. A page of no known sort is never ruled out.
// ponytail: well-known hosts and path words; a site missing here falls back to the model's score alone.
enum PageKind: String, CaseIterable {
    case post, video, podcast, article, blog, docs, release, repo, issue, pull, paper, product, listing, recipe, map, dashboard, course,
        tool, spec, license, design

    // Parts of "host/path", lower case. A trailing or leading slash or dot keeps "video" out of "videocards.example".
    private var links: [String] {
        switch self {
        case .post: ["/status/", "bsky.app/profile/", "/comments/", "news.ycombinator.com/item", "linkedin.com/posts/",
                     "linkedin.com/feed/update/", "linkedin.com/pulse/", "threads.net/@", "threads.com/@", "mastodon.", "lobste.rs/s/", "instagram.com/p/"]
        case .video: ["youtube.com/watch", "youtube.com/shorts/", "youtube.com/live/", "youtu.be/", "vimeo.com/", "/video/", "/videos/", "/watch/", "/watch",
                      "ted.com/talks/", "twitch.tv/", "loom.com/share/", "dailymotion.com/", "tiktok.com/", "/talks/", "/talk/",
                      "/reel/", "nebula.tv/", "streamable.com/", "media.ccc.de/v/", "wistia.com/", "screen.studio/share/"]
        case .podcast: ["podcast", "/episode/", "/episodes/", "overcast.fm/", "pca.st/", "pocketcasts.com/", "transistor.fm/", "simplecast.com/",
                        "castro.fm/", "snipd.com/", "soundcloud.com/"]
        case .article: ["/article/", "/articles/", "/artikel/", "/artikelen/", "/news/", "/nieuws/", "/story/", "/stories/", "/essays/", "/magazine/",
                        "/opinion/", "/wiki/", "/20", "//news.", "wikipedia.org/",
                        "nytimes.com/", "theguardian.com/", "bbc.co", "reuters.com/", "bloomberg.com/", "ft.com/", "wsj.com/", "economist.com/",
                        "washingtonpost.com/", "cnn.com/", "apnews.com/", "npr.org/", "politico.", "axios.com/", "techcrunch.com/", "arstechnica.com/",
                        "wired.com/", "theverge.com/", "engadget.com/", "404media.co/", "theinformation.com/", "theatlantic.com/", "newyorker.com/",
                        "aeon.co/", "nautil.us/", "nature.com/articles/", "nu.nl/", "nos.nl/", "nrc.nl/", "volkskrant.nl/", "telegraaf.nl/",
                        "ad.nl/", "trouw.nl/", "parool.nl/", "fd.nl/", "tweakers.net/", "bright.nl/", "rtl.nl/", "spiegel.de/", "lemonde.fr/"]
        case .blog: ["/blog/", "/blogs/", "/posts/", "//blog.", "//engineering.", "//eng.", "//tech.", "techblog", ".engineering/", "medium.com/",
                     "substack.com/", "dev.to/", "hashnode.", "ghost.io/", "wordpress.", "/20"]
        case .docs: ["//docs.", "//doc.", "//developer.", "//developers.", "//devdocs.", "//api.", "//learn.", "//help.", "//support.", "//wiki.", "/docs/", "/doc/",
                     "/documentation/", "/reference/", "/references/", "/ref/", "/guide/", "/guides/", "/manual/", "/handbook/", "/tutorial/", "/tutorials/",
                     "/learn/", "/api/", "/api-reference/", "/help/", "/support/", "/howto/", "/man/", "/overview/", "/getting-started/", "/quickstart/", "/introduction/", "/installation/", "/book/", "readthedocs.", "docs.rs/", "/docs"]
        case .release: ["/release", "changelog", "/whatsnew", "/whats-new", "/what-s-new", "release-notes", "releasenotes", "/updates/", "/news/"]
        case .repo: ["github.com/", "gitlab.", "codeberg.org/", "bitbucket.org/", "sr.ht/", "gitea.", "forgejo."]
        case .issue: ["/issues/", "/issue/", "/browse/", "/bugs/", "/bug/", "show_bug", "/ticket/", "/tickets/", "/questions/", "bugzilla.", "bugs.", "/discussions/"]
        case .pull: ["/pull/", "/pulls/", "/merge_requests/", "/pull-requests/", "/compare/", "/+/"]
        case .paper: ["arxiv.org/", "openreview.net/", "doi.org/", "/doi/", "aclanthology.org/", "biorxiv.org/", "medrxiv.org/", "/paper/", "/papers/", "/abs/",
                      "ssrn.com/", "semanticscholar.org/", "sciencedirect.com/science/", "nature.com/articles/", "link.springer.com/", "ieeexplore.", "pubmed.",
                      "usenix.org/", "proceedings.", "jmlr.org/", "pnas.org/", "science.org/", "plos.org/", "hal.science/", "researchgate.net/publication/"]
        case .product: ["/product/", "/products/", "/shop/", "/store/", "//shop.", "//store.", "/dp/", "/gp/", "/p/", "/item/", "/items/", "/package/", "/project/",
                        "/buy/", "/pricing", "bol.com/", "coolblue.", "//amazon.", "ikea.com/", "etsy.com/listing/", "producthunt.com/", "/collections/",
                        "apps.apple.com/", "chromewebstore.", "#root"]  // "#root": a site's front page, or a page right under it
        case .listing: ["marktplaats.nl/", "ebay.", "/itm/", "craigslist.", "gumtree.", "vinted.", "funda.nl/", "pararius.", "2dehands.be/",
                        "kleinanzeigen.de/", "leboncoin.fr/", "airbnb.", "booking.com/hotel/", "/listing/", "/listings/", "/advertentie", "/annonce",
                        "kamernet.nl/", "autoscout24.", "reverb.com/item/", "zillow.com/", "rightmove.co.uk/", "/jobs/", "/vacatures/"]
        case .recipe: ["/recipe", "/recept", "/rezept", "allerhande", "allrecipes.", "seriouseats.com/", "epicurious.com/", "smittenkitchen.com/",
                       "bonappetit.com/", "food52.com/", "delish.com/", "kingarthurbaking.com/"]
        case .map: ["/maps", "//maps.", "openstreetmap.org/", "/map/", "/kaart", "citymapper.com/", "komoot.", "alltrails.com/", "strava.com/routes/"]
        case .dashboard: ["dashboard", "grafana", "datadog", "console.aws.", "console.cloud.", "portal.azure.", "/d/", "/analytics", "analytics.",
                          "/insights", "/metrics", "/monitor", "posthog.com/", "mixpanel.com/", "amplitude.com/", "metabase", "sentry.io/", "looker"]
        case .course: ["/course/", "/courses/", "/lecture", "coursera.org/", "udemy.com/", "edx.org/", "khanacademy.org/", "ocw.", "/class/", "/classes/",
                       "syllabus", "/cursus", "egghead.io/", "frontendmasters.com/", "brilliant.org/", "skillshare.com/"]
        case .tool: ["calculator", "/calc", "converter", "generator", "/tools/", "/tool/", "playground", "checker", "regex101.com/", "check", "simulator",
                     "excalidraw.com/", "jsfiddle.net/", "codepen.io/"]
        case .spec: ["/rfc", "rfc-editor.org/", "w3.org/", "whatwg.org/", "/spec/", "/specs/", "specification", "datatracker.ietf.org/", "/standard/", "iso.org/",
                     "tc39.es/", "eur-lex.europa.eu/"]
        case .license: ["/license", "/licence", "/licentie"]
        case .design: ["figma.com/", "sketch.com/s/", "dribbble.com/", "behance.net/", "framer.com/projects/", "penpot.app/", "canva.com/design/"]
        }
    }
    // Whole words of the title that say the sort whatever the address: "… explained - YouTube", "Changelog · Lumen".
    private var labels: Set<String> {
        switch self {
        case .post: []
        case .video: ["youtube", "vimeo", "video", "videos"]
        case .podcast: ["podcast", "podcasts", "episode"]
        case .article: ["nieuws", "wikipedia", "magazine"]
        case .blog: ["blog"]
        case .docs: ["docs", "documentation", "documentatie", "reference", "guide", "manual", "handbook", "tutorial"]
        case .release: ["changelog", "release", "releases", "released", "#.#"]  // "#.#": a version number, "Lumen 2.4"
        case .issue: ["issue", "issues"]
        case .paper: ["paper", "preprint", "arxiv"]
        case .recipe: ["recipe", "recipes", "recept", "rezept"]
        case .map: ["map", "maps", "openstreetmap"]
        case .dashboard: ["dashboard", "dashboards", "grafana"]
        case .course: ["course", "lecture", "syllabus", "cursus"]
        case .tool: ["calculator", "converter", "generator", "playground", "checker"]
        case .spec: ["rfc", "specification"]
        case .license: ["license", "licence"]
        case .design: ["figma"]
        case .pull: []
        case .repo, .product, .listing: []
        }
    }
    static func needles(_ kinds: Set<PageKind>) -> [String: [String]] {
        ["links": Set(kinds.flatMap(\.links)).sorted(), "labels": Set(kinds.flatMap(\.labels)).sorted()]
    }

    // Every word he types asks about the same pages again.
    private static let guardian = NSLock()
    nonisolated(unsafe) private static var known = [String: Set<PageKind>]()
    static func sorts(_ e: Entry) -> Set<PageKind> {
        let key = e.kind + e.url + "\n" + e.title
        if let hit = guardian.withLock({ known[key] }) { return hit }
        let found = read(e)
        guardian.withLock {
            if known.count > 2048 { known.removeAll() }
            known[key] = found
        }
        return found
    }
    private static func read(_ e: Entry) -> Set<PageKind> {
        guard ["page", "post"].contains(e.kind), let url = URL(string: e.url), let host = url.host()?.lowercased() else { return [] }
        // "//" stands before the host, so "//docs." is a host that starts with it.
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let link = "//" + site + url.path().lowercased() + (url.path().hasSuffix("/") ? "" : "/"), version = e.title.range(of: #"(?<![\d.])\d{1,3}\.\d{1,2}(?!\d)"#, options: .regularExpression) != nil
        let title = Set(Pointing.tokens(e.title)).union(version ? ["#.#"] : [])
        var found = Set(allCases.filter { kind in kind.links.contains(where: link.contains) || !kind.labels.isDisjoint(with: title) })
        let parts = url.pathComponents.filter { $0 != "/" }
        let forge = !found.isDisjoint(with: [.issue, .pull, .release]) || parts.count != 2
        if found.contains(.repo), forge { found.remove(.repo) }
        // A dated path is a news story or a blog post; "/2024-guide" and "/2000/" alone are not.
        let dated = zip(parts, parts.dropFirst()).contains { $0.count == 4 && $0.hasPrefix("20") && $0.allSatisfy(\.isNumber) && $1.count <= 2 && $1.allSatisfy(\.isNumber) }
        for kind in [PageKind.article, .blog] where !dated && link.contains("/20") && kind.labels.isDisjoint(with: title)
            && !kind.links.contains(where: { $0 != "/20" && link.contains($0) }) { found.remove(kind) }
        if found.contains(.post) { found = site.hasSuffix("youtube.com") ? [.video] : [.post] }
        if !found.isDisjoint(with: [.issue, .pull]) { found.subtract([.article, .blog, .docs, .product, .dashboard, .tool]) }
        if found.contains(.video) { found.subtract([.article, .blog, .docs, .product, .post, .tool, .course]) }
        return found
    }

    // A site's front page, or a page right under it, that shows no other sort: where a product is usually shown. Enough to
    // find "that product page", never to rule the page out as something else.
    static func front(_ e: Entry) -> Bool {
        guard e.kind == "page", let url = URL(string: e.url), url.host() != nil else { return false }
        return url.pathComponents.filter { $0 != "/" }.count <= 1 && sorts(e).isEmpty
    }
}
