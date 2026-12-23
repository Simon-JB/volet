import Foundation
import Testing
@testable import FastFinderCore

@Suite struct InboxTests {
    func one(_ name: String, _ text: String = "", from: [String] = [], title: String = "", own: Set<String> = []) -> [String] {
        let r = InboxNames.suggest(Arrival(name: name, arrived: "2026-12-20", sources: from, text: text, title: title), own: own)
        return [r.name, r.trust.rawValue]
    }
    @Test func documents() {
        #expect(one("document(3).pdf", "EDF\nFacture du 12/03/2026\nMontant TTC 84,20 EUR\nA payer avant le 02/04/2026\nedf.fr", from: ["https://espace-client.edf.fr/x/document.pdf", "https://espace-client.edf.fr/"]) == ["EDF – Facture – 2026-03-12.pdf", "sure"])
        #expect(one("8f3a22c1.pdf", "LA BANQUE LUNE\nRelevé de compte\nPériode du 01/11/2026 au 30/11/2026\nM. Martin né le 02/03/1980", from: ["https://www.labanquelune.fr/releves"]) == ["La Banque Lune – Relevé de compte – 2026-11.pdf", "sure"])
        #expect(one("INV-2026-00123.pdf", "Invoice\nInvoice date: March 3, 2026\nDue April 2, 2026\nNimbus Hosting Ltd\nbilling@nimbus.io\nBill to: jean@studiokiwi.fr", from: ["https://mail.google.com/mail/u/0"], own: ["studiokiwi"]) == ["Nimbus – Invoice – 2026-03-03.pdf", "sure"])
        #expect(one("scan0012.pdf", "Garage Petit SARL\n12 rue Haute\nDevis\nLe 4 février 2026\nTotal 960 EUR") == ["Garage Petit – Devis – 2026-02-04.pdf", "likely"])
        // The day of the trip, not that of the purchase.
        #expect(one("eticket_99812345678.pdf", "Billet électronique\nEmis le 2 décembre 2026\nParis - Lisbonne\nLe 3 janvier 2027 à 9h40\nwww.airlune.com") == ["Airlune – Billet – 2027-01-03.pdf", "sure"])
    }
    @Test func keepsWhatIsFine() {
        for n in ["Rapport détaillé Google Ads.csv", "Contrat location Lisbonne.pdf", "Plan du jardin.png", "BudgetPrevisionnel2027.xlsx"] { #expect(one(n, "Facture\n12/03/2026", from: ["https://www.edf.fr"]) == [n, "clear"], "\(n)") }
        for n in ["document(3)", "IMG_2041", "facture", "download", "8f3a22c1-1b2c-4d5e", "Facture_2026_0312", "image (4)", "file%20name%20here", "invoice-00123", "xKdQwZ", "image1", "scan12 document3"] { #expect(!InboxNames.isClear(n), "\(n)") }
    }
    @Test func saysNothingRatherThanGuess() {
        #expect(one("8f3a22c1.pdf", "Bonjour,\nvous trouverez dans ce long courrier la facture dont nous avions parlé la semaine dernière") == ["8f3a22c1.pdf", "unknown"])
        #expect(one("facture.pdf", "Facture\nsans rien d'autre") == ["facture.pdf", "unknown"])
        #expect(one("download.zip", from: ["https://www.edf.fr"]) == ["download.zip", "unknown"])
        // Could be April or March.
        #expect(one("invoice.pdf", "Invoice\nDate: 03/04/2026\nwww.nimbus.io") == ["Nimbus – Invoice.pdf", "likely"])
    }
    @Test func titles() {
        #expect(one("8f3a22c1.pdf", title: "Microsoft Word - The state of retail in 2026.docx") == ["The state of retail in 2026.pdf", "likely"])
        #expect(one("download.pptx", "Facture électronique", title: "RETOUR D'EXPERIENCE MAGASINS") == ["Retour d'experience magasins.pptx", "likely"])
        for t in ["Untitled", "Document1", "layout_v3_final_print", "https://a.fr/une page"] { #expect(InboxNames.title(t).isEmpty, "\(t)") }
    }
    @Test func keepsWhatTheOldNameSaid() {
        let from = ["https://app.revenuecat.com/x"]
        #expect(one("rc-1760000000000-Churn-20240201-20261101.csv", "date,rate", from: from) == ["Revenuecat – Export – Churn – 2024-02-01 to 2026-11-01.csv", "likely"])
        #expect(one("facture_garage_991234567890.pdf", "EDF\nFacture du 12/03/2026\nedf.fr", from: ["https://edf.fr/"])[0] == "EDF – Facture – garage – 2026-03-12.pdf")
        #expect(one("facture-EDF.pdf", "EDF\nFacture du 12/03/2026\nedf.fr", from: ["https://edf.fr/"])[0] == "EDF – Facture – 2026-03-12.pdf")
        #expect(InboxNames.period("a-20261340") == nil && InboxNames.period("x_2026-02-01") == "2026-02-01")
    }
    @Test func checksTheModel() {
        let a = Arrival(name: "8f3a22c1.pdf", arrived: "2026-12-20", text: "Studio Kiwi\nPlan de maintenance annuel\nVersion du 4 mars 2026")
        #expect(InboxNames.suggest(a, sender: "Studio Kiwi", title: "Plan de maintenance annuel", date: "2026-03-04")?.name == "Studio Kiwi – Plan de maintenance annuel – 2026-03-04.pdf")
        // Neither the sender, nor the date, nor the title may be made up.
        #expect(InboxNames.suggest(a, sender: "Acme", title: "Plan de maintenance annuel", date: "2026-05-01")?.name == "Plan de maintenance annuel.pdf")
        #expect(InboxNames.suggest(a, sender: "", title: "Quarterly revenue forecast", date: "") == nil && InboxNames.suggest(a, sender: "", title: "Plan de maintenance 2031", date: "") == nil)
    }
    @Test func picturesOfScreens() {
        func l(_ t: String, _ x: Double, _ y: Double, _ h: Double = 0.015) -> PictureText.Line { .init(t, CGRect(x: x, y: y, width: 0.1, height: h)) }
        let menu = ["Arc", "File", "Edit", "View", "Bookmarks", "Help"].enumerated().map { l($0.element, Double($0.offset) * 0.05, 0.975) }
        let page = [l("Mon 14 Dec 09:41", 0.9, 0.976), l("Mes comptes", 0.1, 0.94), l("espace.banquelune.fr/pea", 0.3, 0.9), l("Compte-titres PEA", 0.1, 0.7, 0.04), l("Ouvert le 17/05/2011", 0.1, 0.6)]
        let p = PictureText(menu + page, isScreen: true)
        #expect(p.text == "Compte-titres PEA\nOuvert le 17/05/2011" && p.largest == "Compte-titres PEA" && p.site == "espace.banquelune.fr")
        // A letter keeps its address, and a page about files its words.
        let letter = [l("EDF", 0.1, 0.96, 0.03), l("www.edf.fr", 0.1, 0.93), l("Facture", 0.1, 0.8)]
        #expect(PictureText(letter, isScreen: false).text == "EDF\nwww.edf.fr\nFacture" && PictureText([l("Edit your file", 0.1, 0.95), l("Summary", 0.1, 0.5)], isScreen: true).text == "Edit your file\nSummary")
        #expect(PictureText.address("espace.banquelune.frlcompteslpea") == "espace.banquelune.fr" && PictureText.address("www.edf.fr") == "www.edf.fr" && PictureText.address("Q https://app.lune.com/a?b=1") == "app.lune.com")
        #expect(PictureText.address("Rapport.pdf") == nil && PictureText.address("jean@a.fr") == nil && PictureText.address("voir a.fr pour la suite") == nil)
    }
    @Test func aLogoIsNotAWord() {
        func l(_ t: String, _ x: Double, _ y: Double, _ h: Double = 0.015) -> PictureText.Line { .init(t, CGRect(x: x, y: y, width: 0.3, height: h)) }
        let page = [l("Œtr Lunatab", 0.02, 0.9, 0.027), l("Vos données, votre choix", 0.41, 0.79, 0.024), l("Pour mesurer votre usage de Lunatab, avec Google", 0.41, 0.76), l("Ces données sont liées à votre compte", 0.41, 0.7)]
        let p = PictureText(page, isScreen: true)
        #expect(p.largest == "Lunatab – Vos données, votre choix" && p.text.hasPrefix("Lunatab\nVos données"))
        // A name in two words stays whole, as does a first word that can't be told from a logo.
        #expect(PictureText([l("Air Lune", 0.1, 0.9, 0.03), l("Volez avec Air Lune", 0.1, 0.5)], isScreen: true).largest == "Air Lune")
        #expect(PictureText([l("Mon Compte", 0.1, 0.9, 0.03), l("Compte courant", 0.1, 0.5)], isScreen: true).largest == "Mon Compte")
        #expect(PictureText([l("Guide du jardin", 0.1, 0.5, 0.03), l("en hiver doux", 0.1, 0.46, 0.03)], isScreen: true).largest == "Guide du jardin en hiver doux")
        let x = Arrival(name: "Capture d’écran 2026-12-23 à 10.31.27.png", arrived: "2026-12-23", text: p.text, title: p.largest, isScreenshot: true)
        #expect(InboxNames.suggest(x, sender: "", title: "Lunatab Vos données, votre choix", date: "2026-12-23")?.name == "Lunatab – Vos données, votre choix – 2026-12-23.png")
        // Those a page only mentions didn't make it.
        for s in ["Google", "Amplitude, Google"] { #expect(InboxNames.suggest(x, sender: s, title: p.largest, date: "2026-12-23")?.name == "Lunatab – Vos données, votre choix – 2026-12-23.png") }
        #expect(InboxNames.suggest(x, sender: "Lunatab", title: "Vos données, votre choix", date: "2026-12-23")?.name == "Lunatab – Vos données, votre choix – 2026-12-23.png")
        #expect(InboxNames.suggest(x).name == "Lunatab – Vos données, votre choix – 2026-12-23.png")
    }
    @Test func leavesOutOneselfAndUnclearDays() {
        func name(_ text: String, _ sender: String, _ date: String) -> String? { InboxNames.suggest(Arrival(name: "IMG_1.png", arrived: "2026-12-20", text: text), sender: sender, title: "Compte-titres PEA", date: date, person: ["camille", "martin"])?.name }
        #expect(name("M. MARTIN DURAND CAMILLE\nCompte-titres PEA\n17-05-11", "M. MARTIN DURAND CAMILLE", "2011-05-17") == "Compte-titres PEA.png")
        #expect(name("Banque Lune\nCompte-titres PEA\nOuvert le 17/05/2011", "Banque Lune", "2011-05-17") == "Banque Lune – Compte-titres PEA – 2011-05-17.png")
        #expect(name("Camille Petit\nCompte-titres PEA", "Camille Petit", "") == "Camille Petit – Compte-titres PEA.png")
        for (t, first, clear) in [("03/04/2026", false, false), ("03/04/2026", true, true), ("2026-04-03", false, true), ("3 avril 2026", false, true), ("26-04-03", true, false)] { #expect(AskChanges.isClear(day: "2026-04-03", in: t, dayFirst: first) == clear, "\(t)") }
    }
    @Test func whatPicturesShow() {
        func name(_ text: String, _ maker: String, _ title: String, _ date: String, _ kind: String) -> String? { InboxNames.suggest(Arrival(name: "IMG_1.png", arrived: "2026-12-20", text: text), sender: maker, title: title, date: date, seen: (kind, "2026-12-02"))?.name }
        #expect(name("Ch3\nPLA\nMurelo\nSDB", "", "Plan d'aménagement", "", "plan") == "Plan d'aménagement – 2026-12-02.png")
        #expect(name("Ch3\nPLA\nMurelo\nSDB", "Lune Immobilier", "Résidence Victor 12", "2018-01-28", "plan d'étage") == "Plan d'étage – 2026-12-02.png")
        #expect(name("O copies downbaded on Muse.com by jean on Dec 2, 2026\nHe's A Pirate\nHans Zimmer & KlaiLS Badelt", "Hans Zimmer & Klaus Badelt", "He's A Pirate", "2026-12-02", "partition") == "Hans Zimmer & Klaus Badelt – He's A Pirate.png")
        #expect(name("He's A Pirate\nHans Zimmer & KlaiLS Badelt", "Hans Zimmer", "une partition de He's a Pirate", "", "musique") == "Hans Zimmer – Partition de He's a Pirate.png")
        #expect(name("He's A Pirate\nHans Zimmer & KlaiLS Badelt", "Hans Zimmer", "une partition de la chanson He's a Pirate", "", "musique")?.hasPrefix("Hans Zimmer – Partition de la chanson He's a Pirate") == true)
        #expect(name("Salon", "ligne O", "l'entrée d'une maison", "", "") == "Entrée d'une maison – 2026-12-02.png")
        #expect(name("", "", "", "", "") == nil)
    }
    @Test func modelAlone() {
        let a = Arrival(name: "8f3a22c1.pdf", arrived: "2026-12-20", text: "Orange\nFacture du 2 avril 2026\nInternet et mobile")
        #expect(InboxNames.suggest(a, sender: "Orange Facture", title: "Internet et mobile", date: "2026-04-02")?.name == "Orange – Internet et mobile – 2026-04-02.pdf")
        #expect(InboxNames.suggest(a, sender: "Facture Internet mobile", title: "Facture internet et mobile", date: "")?.name.hasPrefix("Facture internet et mobile") == true)
        let good = InboxNames.alone(a, "Orange – Facture – 2026-04-02.pdf"), made = InboxNames.alone(a, "Vodafone Facture")
        #expect(good?.name == "Orange – Facture – 2026-04-02.pdf" && good?.isWritten == true && made?.isWritten == false && InboxNames.alone(a, "Orange – Facture – 2026-03-12")?.isWritten == false)
        let c = Arrival(name: "rc-1760000000000-Churn-20240201-20261101.csv", arrived: "2026-12-20", sources: ["https://app.revenuecat.com/x"], text: "date,churn rate")
        #expect(InboxNames.suggest(c, sender: "app.revenuecat.com", title: "Churn rate 2024-02-01 to 2026-11-01", date: "")?.name == "Revenuecat – Churn rate 2024-02-01 to 2026-11-01.csv")
        #expect(InboxNames.alone(c, "Churn rate 2024-02-01 to 2026-11-01")?.isWritten == true)
        #expect(InboxNames.alone(a, "../x/Facture")?.name.contains("/") == false && InboxNames.alone(a, " ") == nil)
    }
    @Test func learnsPlaces() {
        var m = InboxMemory()
        func place(_ who: String, _ type: String, _ name: String = "a.pdf", gone: Bool = false) -> InboxMemory.Place? { m.place(who: who, type: type, name: name) { _ in !gone } }
        func learn(_ who: String, _ type: String, _ to: String, _ name: String = "a.pdf") { m.learn(InboxMemory.keys(who: who, type: type, name: name), to) }
        #expect(place("EDF", "Facture") == nil)
        learn("EDF", "Facture", "/P/Factures")
        #expect(place("EDF", "Facture")?.folder == "/P/Factures" && place("EDF", "Facture")?.isSure == false && place("edf", "Contrat")?.folder == "/P/Factures" && place("EDF", "Facture", gone: true) == nil)
        #expect(place("EDF", "Facture")?.why == "your last “Facture” from EDF went there" && place("EDF", "")?.why == "your last file from EDF went there")
        // One bill says little of the bills of others.
        #expect(place("Orange", "Facture") == nil)
        learn("Free", "Facture", "/P/Factures"); learn("EDF", "Facture", "/P/Factures")
        #expect(place("Orange", "Facture")?.folder == "/P/Factures" && place("EDF", "")?.why == "2 files from EDF went there")
        // Here and there is no habit.
        for f in ["/A", "/B", "/C"] { learn("Drive", "", f) }
        #expect(place("Drive", "") == nil)
        for _ in 0..<3 { learn("", "", "/Sport", "run.gpx"); learn("", "", "/Divers", "x.pdf") }
        #expect(place("", "", "b.gpx")?.folder == "/Sport" && place("", "", "b.gpx")?.isSure == true && place("", "", "b.pdf") == nil)
        m.folderMoved("/P", "/Q")
        #expect(place("Free", "Facture")?.folder == "/Q/Factures")
        m.unlearn(InboxMemory.keys(who: "Free", type: "Facture", name: "a.pdf"), "/Q/Factures")
        #expect(place("Free", "") == nil && place("EDF", "Facture")?.count == 2)
        #expect(InboxMemory.isPassing("a.pdf.crdownload") && InboxMemory.isPassing(".DS_Store") && !InboxMemory.isPassing("a.pdf"))
        #expect(InboxMemory.typed("Bail", for: "x.pdf") == "Bail.pdf" && InboxMemory.typed("Bail.PDF", for: "x.pdf") == "Bail.PDF" && InboxMemory.typed("v1.2", for: "x.pdf") == "v1.2.pdf" && InboxMemory.typed("a/b", for: "x") == nil && InboxMemory.typed(" ", for: "x") == nil)
    }
    @Test func knowsAFileSavedAgain() {
        var m = InboxMemory()
        let made = Date(timeIntervalSince1970: 1000), later = Date(timeIntervalSince1970: 9000)
        m.handled = ["1", "7"]
        m.settle([("1", "/D/a.txt", made), ("2", "/D/b.txt", made)], keeping: ["7"], isWhole: true)
        #expect(m.handled == ["1", "7"])
        // The same document under a new number, then another file that takes its name.
        m.settle([("3", "/D/a.txt", made), ("2", "/D/b.txt", made)], keeping: [], isWhole: true)
        #expect(m.handled == ["3"])
        m.settle([("4", "/D/a.txt", later)], keeping: [], isWhole: true)
        #expect(m.handled.isEmpty)
        // Nothing is forgotten while a folder can't be read.
        m.handled = ["4"]; m.settle([("4", "/D/a.txt", later)], keeping: [], isWhole: true)
        m.settle([], keeping: [], isWhole: false)
        #expect(m.handled == ["4"] && m.settle([("5", "/D/a.txt", later)], keeping: [], isWhole: true) && m.handled == ["5"])
        // What an earlier version wrote can still be read.
        #expect((try? JSONDecoder().decode(InboxMemory.self, from: Data(#"{"handled":["9"],"places":{},"own":[],"known":[]}"#.utf8)))?.handled == ["9"])
    }
    @Test func learnsFromTitles() {
        var m = InboxMemory()
        func learn(_ old: String, _ new: String, _ to: String) { m.learn(InboxMemory.keys(who: "", type: "", name: old, titles: [new, old]), to) }
        func place(_ old: String, _ new: String) -> InboxMemory.Place? { m.place(who: "", type: "", name: old, titles: [new, old]) { _ in true } }
        learn("Capture d’écran 2026-12-23 à 10.31.27.png", "Lunatab – Vos données – 2026-12-23.png", "/Lunatab")
        #expect(place("Capture d’écran 2026-12-24 à 9.png", "Lunatab – Accueil.png") == nil)
        learn("Capture d’écran 2026-12-23 à 11.02.10.png", "Lunatab – Tarifs – 2026-12-23.png", "/Lunatab")
        let p = place("Capture d’écran 2026-12-24 à 9.png", "Lunatab – Accueil.png")
        #expect(p?.folder == "/Lunatab" && p?.word == "Lunatab" && p?.count == 2)
        // The old name counts as well as the new one. That it is a screenshot doesn't.
        #expect(place("lunatab-export.csv", "Export.csv")?.folder == "/Lunatab" && place("Capture d’écran 2026-12-24 à 9.png", "Autre chose.png") == nil)
        // A word found everywhere says nothing.
        for f in ["/A", "/B", "/C"] { learn("x.png", "Accueil \(f.dropFirst()).png", f) }
        #expect(place("x.png", "Accueil.png") == nil && place("x.png", "Lunatab – Accueil.png")?.folder == "/Lunatab")
        // Who it is from says more.
        m.learn(InboxMemory.keys(who: "EDF", type: "", name: "a.pdf"), "/EDF")
        #expect(m.place(who: "EDF", type: "", name: "a.pdf", titles: ["Lunatab.pdf"]) { _ in true }?.folder == "/EDF")
    }
    @Test func followsDatedFolders() {
        func learned(_ f: String, _ w: String, _ a: String = "2026-12-23") -> String { DatedFolders.learned(f, written: w, arrived: a) }
        #expect(learned("/P/Factures/2026", "2026-03-12") == "/P/Factures/{y}" && learned("/P/Factures", "2026-03-12") == "/P/Factures")
        #expect(learned("/P/2026/03 - Mars", "2026-03-12") == "/P/{y}/{mm} - {fc}" && learned("/P/2026-03", "2026-03-12") == "/P/{y}-{mm}" && learned("/P/2026/T1/EDF", "2026-03-12") == "/P/{y}/T{q}/EDF")
        // By the day it came when that is what fits, and not at all for the name of a project or a month outside a year.
        #expect(learned("/P/2026/12", "2025-03-12") == "a:/P/{y}/{mm}" && learned("/P/Rome 2026", "2026-03-12") == "/P/Rome 2026" && learned("/P/03", "2026-03-12") == "/P/03" && learned("/P/2019", "2026-03-12") == "/P/2019")
        let there: Set = ["/P", "/P/Factures", "/P/Factures/2026", "/P/Rome 2026", "/P/Relevés 2026", "/P/Relevés 2027"]
        func go(_ f: String, _ w: String, _ a: String = "2027-01-05") -> String? { DatedFolders.folder(f, written: w, arrived: a) { there.contains($0) }.map { $0.path + ($0.isMissing ? " new" : "") } }
        #expect(go("/P/Factures/{y}", "2026-12-30") == "/P/Factures/2026" && go("/P/Factures/{y}", "2027-01-02") == "/P/Factures/2027 new" && go("a:/P/Factures/{y}", "2026-12-30") == "/P/Factures/2027 new" && go("/P/Factures/{y}", "") == "/P/Factures/2027 new")
        #expect(go("/P/{y}/{mm} - {fc}", "2027-02-03") == "/P/2027/02 - Février new" && go("/P/{y}/{mm}", "2026") == nil && go("/Gone/{y}", "2027-01-02") == nil && go("/P/Nowhere", "2027") == nil)
        // A folder for that year is used if there is one, but not made.
        #expect(go("/P/Relevés 2026", "2027-01-02") == "/P/Relevés 2027" && go("/P/Rome 2026", "2027-01-02") == "/P/Rome 2026")
        // Lessons from several years are one habit.
        var m = InboxMemory()
        for (f, w) in [("/P/Factures/2025", "2025-02-01"), ("/P/Factures/2026", "2026-02-01")] { m.learn(["|facture"], learned(f, w)) }
        let p = m.place(who: "", type: "Facture", name: "a.pdf", written: "2027-01-02", arrived: "2027-01-05") { there.contains($0) }
        #expect(p?.folder == "/P/Factures/2027" && p?.isMissing == true && p?.count == 2)
        m.folderMoved("/P", "/Q")
        #expect(m.places["|facture"] == ["/Q/Factures/{y}": 2])
        #expect(DatedFolders.written(in: "EDF – Facture – 2026-03-12.pdf", arrived: "2026-12-23") == "2026-03-12" && DatedFolders.written(in: "Export – 2024-02-01 to 2026-11-01.csv", arrived: "2026-12-23") == "2026-11-01" && DatedFolders.written(in: "IMG_2041.jpg", arrived: "2026-12-23") == "")
        #expect(DatedFolders.shown("/P/Factures/2026/03 - Mars") == "Factures/2026/03 - Mars" && DatedFolders.shown("/P/Factures") == nil)
    }
    @Test func makesADatedFolderAndTakesItBack() throws {
        let d = NSTemporaryDirectory() + "inbox-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: d + "/Factures", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: d) }
        for n in ["a", "b"] { try n.write(toFile: d + "/\(n).pdf", atomically: true, encoding: .utf8) }
        let to = d + "/Factures/2027/01", r = FileOperations.putAway([(d + "/a.pdf", to, "A.pdf"), (d + "/b.pdf", to, "B.pdf")], making: [to])
        #expect(r.errors.isEmpty && Paths.exists(to + "/A.pdf") && Paths.exists(to + "/B.pdf"))
        #expect(FileOperations.undo(r.undo).errors.isEmpty && Paths.exists(d + "/a.pdf") && Paths.exists(d + "/b.pdf") && !Paths.exists(d + "/Factures/2027") && Paths.exists(d + "/Factures"))
    }
    @Test func makesTheFolderItMovesTo() throws {
        let d = NSTemporaryDirectory() + "making-\(UUID().uuidString)", to = d + "/New/Deep"
        try FileManager.default.createDirectory(atPath: d + "/Own", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: d) }
        try "a".write(toFile: d + "/a.txt", atomically: true, encoding: .utf8)
        for kind in [TransferKind.move, .copy] {
            let r = FileOperations.making(to) { FileOperations.transfer(kind, [d + "/a.txt"], into: to, policy: .keepBoth) }
            #expect(r.errors.isEmpty && Paths.exists(to + "/a.txt") && Paths.exists(d + "/a.txt") == (kind == .copy))
            #expect(FileOperations.undo(r.undo).errors.isEmpty && Paths.exists(d + "/a.txt") && !Paths.exists(d + "/New"))
        }
        // A folder can't go into itself: the one made for it doesn't stay either.
        let r = FileOperations.making(d + "/Own/In") { FileOperations.transfer(.move, [d + "/Own"], into: d + "/Own/In", policy: .keepBoth) }
        #expect(!r.errors.isEmpty && r.undo.isEmpty && Paths.exists(d + "/Own") && !Paths.exists(d + "/Own/In"))
    }
    @Test func putsAwayAndBack() throws {
        let d = NSTemporaryDirectory() + "inbox-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: d + "/To", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: d) }
        for (n, t) in [("a.pdf", "1"), ("b.pdf", "2"), ("To/EDF.pdf", "old")] { try t.write(toFile: d + "/" + n, atomically: true, encoding: .utf8) }
        let r = FileOperations.putAway([(d + "/a.pdf", d + "/To", "EDF.pdf"), (d + "/b.pdf", d, "B.pdf"), (d + "/gone.pdf", d, "x.pdf")])
        func read(_ n: String) -> String? { try? String(contentsOfFile: d + "/" + n, encoding: .utf8) }
        #expect(read("To/EDF.pdf") == "old" && r.produced.count == 2 && r.failed == [d + "/gone.pdf"] && read(String(r.produced[0].dropFirst(d.count + 1))) == "1")
        #expect(try FileManager.default.contentsOfDirectory(atPath: d).contains("B.pdf"))
        let back = FileOperations.undo(r.undo)
        #expect(back.errors.isEmpty && read("a.pdf") == "1" && FileOperations.putAway([(d + "/a.pdf", d + "/None", "a.pdf")]).failed.count == 1 && read("a.pdf") == "1")
    }
    @Test func saysTheDateOnce() {
        let x = Arrival(name: "download.pptx", arrived: "2026-12-20", text: "Bilan des magasins novembre 2026")
        #expect(InboxNames.suggest(x, sender: "", title: "Bilan des magasins novembre 2026", date: "2026-11")?.name == "Bilan des magasins novembre 2026.pptx")
        #expect(InboxNames.suggest(x, sender: "", title: "Bilan des magasins", date: "2026-11")?.name == "Bilan des magasins – 2026-11.pptx")
    }
    @Test func factsForPlaces() {
        let f = InboxNames.facts(Arrival(name: "x.pdf", arrived: "2026-12-20", sources: ["https://espace-client.edf.fr/"], text: "EDF\nFacture du 12/03/2026\nedf.fr"))
        #expect(f.who == "EDF" && f.type == "Facture")
        let c = InboxNames.facts(Arrival(name: "x.csv", arrived: "2026-12-20", sources: ["https://app.revenuecat.com/x"], text: "a,b"))
        #expect(c.who == "Revenuecat" && c.type == "")
    }
    @Test func senders() {
        let bill = Arrival(name: "facture (1).pdf", arrived: "2026-12-20", text: "Orange\nFacture du 02/04/2026")
        #expect(InboxNames.suggest(bill, known: ["Orange"]).name == "Orange – Facture – 2026-04-02.pdf" && InboxNames.suggest(bill).name == "Facture – 2026-04-02.pdf")
        #expect(InboxNames.brand("https://espace-client.edf.fr/a") == "edf" && InboxNames.brand("https://www.impots.gouv.fr") == "impots" && InboxNames.brand("https://shop.acme.co.uk/x") == "acme")
        #expect(InboxNames.brand("https://mail.google.com/x") == nil && InboxNames.brand("message://a@b.fr") == nil && InboxNames.brand("https://192.168.1.4/x") == nil)
        #expect(InboxNames.spelled("credit-lune", in: "Le Crédit Lune vous informe. www.credit-lune.fr").name == "Crédit Lune")
        #expect(InboxNames.spelled("edf", in: "").name == "EDF")
    }
}
