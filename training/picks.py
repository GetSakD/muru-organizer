"""Practice in picking files from a numbered list, in the app's exact wording (Request.pickPrompt and CustomRules.prompt).
Everything is made up, so the right numbers are known for sure. Nothing comes from a person's files or from a model's answers.
Usage: python picks.py [HOW_MANY]                       writes picks.jsonl (practice) and picks_test.jsonl (other topics, only for scoring)
       python picks.py --score MODEL [--adapter DIR]    how well a model picks from the test lists (Mac)"""
import json
import random
import re
import sys
from pathlib import Path

HERE = Path(__file__).parent
W = json.loads((HERE / "app_wording.json").read_text())
FIRST = "Maya Liam Priya Noah Sofia Ethan Aisha Lucas Hana Diego Emma Arjun Chloe Omar Grace Kenji".split()
PLACES = ["Lisbon", "Tokyo", "Goa", "Seattle", "Oslo", "Cancun", "Denver", "Rome"]
MONTHS = ["January", "March", "April", "June", "August", "October", "December"]

# what people call it: (ways to say it, files as "title | type and category | words from inside", topics it could be mixed up with)
TOPICS = {
    "receipts": (["receipts", "my receipts", "store receipts"], ["Best Buy Receipt {m}|PDFs Money|Best Buy order total paid visa", "Target Receipt {n}|Photos Money|Target subtotal tax total", "Hardware Store Receipt|PDFs Money|receipt paint brushes total due 0.00", "Coffee Shop Receipt|Photos Money|latte muffin total thank you"], ["bills", "taxes", "cooking"]),
    "bills": (["bills", "utility bills", "the bills for the house"], ["Electric Bill {m}|PDFs Money|amount due kilowatt hours", "Water Bill {m}|PDFs Money|water usage gallons amount due", "Internet Bill {m}|PDFs Money|monthly service charge due date", "Gas Bill {m}|PDFs Money|therms used amount due"], ["receipts", "bank", "apartment", "car"]),
    "bank": (["bank statements", "things from my bank", "statements"], ["Checking Statement {m}|PDFs Money|beginning balance deposits withdrawals", "Savings Statement {m}|PDFs Money|interest earned ending balance", "Credit Card Statement {m}|PDFs Money|minimum payment new balance"], ["bills", "taxes"]),
    "taxes": (["tax papers", "taxes", "anything for my taxes"], ["W2 Wage Statement|PDFs Money|wages tips federal income tax withheld", "1099 Interest Form|PDFs Money|interest income payer", "Tax Return Copy|PDFs Money|form 1040 filing status", "Tax Refund Letter|PDFs Money|your refund amount"], ["bank", "pay", "receipts"]),
    "pay": (["pay stubs", "my paychecks"], ["Pay Stub {m}|PDFs Money|gross pay net pay deductions", "Payslip Week {n}|PDFs Money|hours worked rate net pay", "Direct Deposit Notice {m}|PDFs Money|net pay deposited"], ["taxes", "bank", "job"]),
    "resume": (["resumes", "my resume", "old versions of my resume"], ["{f} Resume v{n}|Documents Work|experience education skills", "Resume One Page|PDFs Work|summary experience skills", "Resume for Design Jobs|PDFs Work|portfolio experience tools"], ["job"]),
    "job": (["job applications", "stuff from my job search", "things for getting a job"], ["Cover Letter Bakery|Documents Work|dear hiring manager", "Interview Questions Prep|Documents Work|tell me about yourself", "Job Offer Letter|PDFs Work|pleased to offer you the position", "Reference List|Documents Work|references available"], ["resume", "pay"]),
    "chemistry": (["chemistry", "my chemistry class", "chem homework"], ["Chem Lab Report {n}|Documents School|titration molarity results", "Periodic Table Notes|PDFs School|groups periods electrons", "Chemistry Quiz {n} Review|PDFs School|balance the equation moles", "Acids and Bases Worksheet|PDFs School|ph hydrogen ions"], ["biology"]),
    "math": (["math homework", "calculus", "math stuff"], ["Calculus Homework {n}|PDFs School|find the derivative", "Integrals Cheat Sheet|PDFs School|integration by parts", "Algebra Practice Test|PDFs School|solve for x quadratic", "Limits Worksheet {n}|PDFs School|limit as x approaches"], ["coding"]),
    "history": (["history class", "history essays", "stuff about history"], ["World War 2 Essay|Documents School|allied powers causes of the war", "Civil Rights Movement Notes|Documents School|march on washington 1963", "Ancient Rome Presentation|Documents School|republic senate emperor"], ["language"]),
    "biology": (["biology", "bio notes"], ["Cell Division Notes|Documents School|mitosis prophase metaphase", "Photosynthesis Lab|PDFs School|chlorophyll light reaction", "Genetics Worksheet {n}|PDFs School|punnett square dominant allele"], ["chemistry", "health", "pets", "garden"]),
    "language": (["spanish class", "spanish homework"], ["Spanish Vocabulary Unit {n}|PDFs School|la casa el perro", "Spanish Verb Chart|PDFs School|hablar comer vivir", "Spanish Oral Exam Notes|Documents School|presentacion en espanol"], ["history", "travel"]),
    "college": (["college applications", "applying to college"], ["College Essay Draft {n}|Documents School|a challenge i overcame", "Common App Checklist|PDFs School|deadline recommendations essay", "Scholarship Application|PDFs School|award amount eligibility", "Recommendation Letter Request|Documents School|letter of recommendation college"], ["history", "job"]),
    "travel": (["my trip to {p}", "travel papers", "flights and hotels"], ["Flight Itinerary {p}|PDFs Personal|departure gate boarding", "Hotel Reservation {p}|PDFs Personal|check in check out guests", "Train Tickets {p}|PDFs Personal|seat coach departure", "Packing List {p}|Documents Personal|passport socks charger"], ["passport", "trip photos", "language"]),
    "trip photos": (["vacation photos", "pictures from trips", "photos of {p}"], ["{p} Beach Sunset|Photos Personal|", "{p} Old Town Street|Photos Personal|", "Hiking Group {p}|Photos Personal|", "{p} Skyline at Night|Photos Personal|"], ["travel", "family", "wedding", "pets"]),
    "family": (["family photos", "pictures of my family"], ["Family Dinner {m}|Photos Personal|", "Grandma and {f}|Photos Personal|", "Family Reunion Group|Photos Personal|", "{f} with Cousins|Photos Personal|"], ["trip photos", "birthday", "wedding", "pets"]),
    "birthday": (["birthday stuff", "things for the birthday party"], ["{f} Birthday Invitation|Design Personal|you are invited turning", "Birthday Cake Order|PDFs Personal|chocolate cake happy birthday", "Birthday Party Guest List|Documents Personal|rsvp birthday"], ["family", "wedding", "cooking", "receipts"]),
    "wedding": (["wedding things", "wedding planning"], ["Wedding Guest List|Documents Personal|rsvp plus one", "Wedding Venue Contract|PDFs Personal|ceremony reception deposit", "Wedding Seating Chart|Documents Personal|table 1 table 2"], ["family", "birthday", "music", "apartment"]),
    "health": (["medical papers", "doctor stuff", "health records"], ["Vaccination Record|PDFs Personal|dose date immunization", "Blood Test Results|PDFs Personal|cholesterol glucose range", "Dentist Appointment Form|PDFs Personal|patient dental history", "Prescription Details|PDFs Personal|take one tablet daily"], ["insurance", "pets", "biology", "fitness"]),
    "insurance": (["insurance", "insurance papers"], ["Renters Insurance Policy|PDFs Money|policy number coverage", "Health Insurance Card|Photos Personal|member id group", "Insurance Claim Form|PDFs Money|claim number date of loss"], ["health", "car", "apartment", "bills"]),
    "car": (["my car", "car papers", "anything about the car"], ["Car Registration|PDFs Personal|vehicle license plate vin", "Oil Change Invoice|PDFs Money|oil filter mileage", "Car Loan Agreement|PDFs Money|vehicle apr monthly", "Tire Warranty|PDFs Personal|tires tread miles"], ["insurance", "receipts", "bills"]),
    "apartment": (["my apartment", "the lease", "rent papers"], ["Apartment Lease Signed|PDFs Personal|tenant landlord premises", "Rent Receipt {m}|PDFs Money|rent received unit", "Move In Checklist|PDFs Personal|apartment condition walls floors", "Letter from Landlord|PDFs Personal|dear tenant building"], ["receipts", "bills", "insurance"]),
    "passport": (["my IDs", "passport and visa", "identity papers"], ["Passport Scan {f}|Photos Personal|passport nationality date of birth", "Visa Application Copy|PDFs Personal|visa type entry", "Drivers License Front|Photos Personal|driver license class"], ["travel", "car"]),
    "cooking": (["recipes", "cooking", "the ones about food"], ["Banana Bread Recipe|Documents Personal|flour sugar bake at 350", "Pasta Sauce Recipe|Documents Personal|tomatoes garlic simmer", "Weekly Meal Plan|Documents Personal|monday chicken tuesday soup", "Curry Recipe|PDFs Personal|cumin turmeric onions"], ["birthday", "receipts", "garden"]),
    "garden": (["gardening", "my garden"], ["Tomato Planting Guide|PDFs Personal|soil spacing sunlight", "Garden Bed Layout|Design Projects|raised bed herbs", "Watering Schedule|Documents Personal|plants water weekly"], ["cooking", "biology", "bills"]),
    "pets": (["my dog", "stuff for the dog"], ["Dog Vaccine Record|PDFs Personal|rabies canine vet", "Dog Training Tips|PDFs Personal|sit stay treats leash", "Puppy at the Park|Photos Personal|", "Vet Visit Summary|PDFs Personal|canine weight exam"], ["health", "family", "trip photos"]),
    "fitness": (["workouts", "gym stuff"], ["Workout Plan Week {n}|PDFs Personal|squats sets reps", "Running Log {m}|Documents Personal|miles pace", "Gym Membership Form|PDFs Personal|membership monthly gym"], ["health", "bills"]),
    "coding": (["my coding projects", "code for the app"], ["Budget App Main|Code Projects|import function return", "Weather App Readme|Code Projects|install run api key", "Todo App Tests|Code Projects|assert equals test"], ["website", "math"]),
    "website": (["my website", "the portfolio site"], ["Portfolio Homepage Mockup|Design Projects|about work contact", "Website Color Palette|Design Projects|hex primary accent", "Portfolio Site Styles|Code Projects|margin font size css"], ["coding", "logo", "resume"]),
    "logo": (["logos", "logo ideas"], ["Bakery Logo Draft {n}|Design Projects|logo", "Logo Sketches Round {n}|Photos Projects|logo sketch", "Band Logo Black|Design Projects|logo vector"], ["website", "music"]),
    "3d printing": (["3D prints", "things I 3D printed"], ["Phone Stand v{n}|Design Projects|stl layer infill", "Cable Clip Model|Design Projects|stl mesh", "Planter Pot Print File|Design Projects|gcode nozzle layer"], ["garden", "logo"]),
    "video": (["videos I edited", "my video projects"], ["Vlog Rough Cut {n}|Videos Projects|", "Short Film Final Edit|Videos Projects|", "Skate Video Edit {n}|Videos Projects|"], ["trip photos", "family", "music"]),
    "music": (["my songs", "music I made"], ["Guitar Demo {n}|Music Projects|", "Song Lyrics Draft|Documents Projects|verse chorus bridge", "Beat Idea {n}|Music Projects|"], ["video", "wedding", "logo"]),
}
# wider requests: files count although their names share no word with the request
WIDE = {
    "applying for work": (["papers for applying to jobs", "everything for getting hired", "my career papers", "employment documents"], ["job", "resume"], ["pay", "college", "website"]),
    "studies": (["school stuff", "my classes", "things I had to study", "coursework"], ["chemistry", "math", "biology", "language", "college"], ["history", "coding"]),
    "going places": (["things from my travels", "everything from when I was away", "holiday things"], ["travel", "trip photos"], ["passport", "family", "language"]),
    "spending": (["what I paid for", "where my money went", "household expenses"], ["receipts", "bills"], ["bank", "taxes", "pay", "insurance", "car", "apartment", "birthday", "fitness", "health", "wedding"]),
    "making things": (["stuff I designed", "things I built or made", "my creative work"], ["website", "3d printing", "video", "coding"], ["logo", "music", "garden", "cooking", "trip photos", "resume", "history", "birthday"]),
    "official": (["proof of who I am", "documents for the border"], ["passport"], ["travel", "car", "insurance", "health"]),
}
WIDE_TEST = {
    "the place I live": (["papers about where I live", "my home paperwork"], ["apartment"], ["bills", "insurance", "receipts", "garden"]),
    "staying in shape": (["exercise things", "getting in shape"], ["fitness"], ["health", "cooking", "bills"]),
    "the animal": (["my animal", "things for the vet"], ["pets"], ["health", "family", "trip photos", "biology"]),
    "the ceremony": (["getting married", "our big day"], ["wedding"], ["family", "birthday", "music", "apartment"]),
}
for wide in (WIDE, WIDE_TEST):
    for t, (say, parts, near) in wide.items():
        TOPICS[t] = (say, [f for k in parts for f in TOPICS[k][1]], parts + near)
TEST = ["pets", "taxes", "history", "wedding", "logo", "apartment", "fitness", "music", *WIDE_TEST]        # never practised, only scored
NOTHING = ["skydiving", "my boat", "beekeeping", "chess club", "the marathon in Boston", "knitting patterns", "stamp collecting", "horse riding lessons", "surfing", "astronomy"]
NOTHING_TEST = ["my motorcycle", "pottery class", "fishing trips", "ballet"]
SAY = ["organize {a}", "sort {a}", "{a}", "can you clean up {a}", "move {a}", "only {a}", "find {a} and sort them", "put {a} in order", "tidy up {a} please"]
PLAN = ["leave out {a}", "not {a}", "only move {a}", "keep {a} where they are", "skip {a}"]
RULES = ["put {a} in a folder called {F}", "always put {a} in {F}", "leave {a} alone", "{a} go in a folder named {F}"]


def fill(s, r):
    return s.format(f=r.choice(FIRST), p=r.choice(PLACES), m=r.choice(MONTHS), n=r.randint(1, 12))


def line(form, r, rules):
    title, kind, words = fill(form, r).split("|")
    name = r.choice([title.replace(" ", "_"), title.lower().replace(" ", "-"), title, f"scan_{r.randint(1, 9999):04d}", f"IMG_{r.randint(1, 9999):04d}", f"document ({r.randint(1, 40)})"])
    name += {"PDFs": ".pdf", "Photos": ".jpg", "Videos": ".mp4", "Music": ".m4a", "Code": ".swift", "Design": ".png"}.get(kind.split()[0], ".docx")
    if rules:       # number. what it is | category, file name or words from inside
        return f"{title} | {kind} {words or name}".strip()
    return f"{title} | {kind} | {name} | {words}"


def one(r, topics, nothing, size=None):
    """(user message, the right numbers)"""
    rules = r.random() < 0.2
    n = size or r.choice([40, 40, 40, 40, 25, 15, 8])
    t = None if r.random() < 0.2 else r.choice(topics)
    about = r.choice(nothing) if t is None else fill(r.choice(TOPICS[t][0]), r)
    near = {t, *(TOPICS[t][2] if t else [])} | {k for k, v in TOPICS.items() if t in v[2]}
    others = [f for k, v in TOPICS.items() if k not in near and k not in WIDE and k not in WIDE_TEST for f in v[1]]
    place = re.search("|".join(PLACES), about)
    right = []
    if t:
        for _ in range(r.randint(1, min(12 if t in WIDE else 8, n // 3))):
            f = r.choice(TOPICS[t][1])
            right.append(line(f.replace("{p}", place[0]) if place else f, r, rules))
    rest = [line(r.choice(others), r, rules) for _ in range(n - len(right))]
    rows = [(x, True) for x in right] + [(x, False) for x in rest]
    r.shuffle(rows)
    lines = "\n".join(f"{i + 1}. {x}" for i, (x, _) in enumerate(rows))
    if rules:
        rule = r.choice(RULES).format(a=about, F=r.choice(["Keep", "Important", "Archive", "Later", "Box A"]))
        user = (f"A person has these rules for their files:\n- {rule}\n\nWhich of these items could one of the rules be about? If you aren't sure about an item, include it.\n"
                f"Each line is: number. what it is | category, file name or words from inside\n\n{lines}\n\n"
                "Reply with ONLY a JSON array of the numbers, for example [2, 5]. If no rule is about any of them, reply [].")
    else:
        user = (f'A person said: "{r.choice(SAY + PLAN).format(a=about)}"\nWhich of these items do they mean? Their folder, file type and dates were already checked, so only judge what each item is about: {about}\n'
                f"Each line is: number. what it is | category | first name | words from inside\n\n{lines}\n\n"
                "Reply with ONLY a JSON array of the numbers that match, for example [2, 5]. If none match, reply [].")
    return user, [i + 1 for i, (_, ok) in enumerate(rows) if ok]


def write(name, rows):
    with (HERE / name).open("w") as f:
        for user, right in rows:
            f.write(json.dumps({"system": W["instructions"], "user": user, "answer": json.dumps(right)}, ensure_ascii=False) + "\n")


def score(model, adapter):
    from mlx_lm import batch_generate, load

    from common import chat, gentle, wait_until_safe
    gentle()
    m, tok = load(model, adapter_path=adapter)
    rows = [json.loads(l) for l in (HERE / "picks_test.jsonl").open()]
    found = missed = extra = unread = empty_ok = empty = 0
    for i in range(0, len(rows), 4):
        wait_until_safe()
        part = rows[i:i + 4]
        for x, text in zip(part, batch_generate(m, tok, [chat(tok, x["system"], x["user"]) for x in part], max_tokens=250).texts):
            want, g = set(json.loads(x["answer"])), re.search(r"\[([\d\s,\"]*)\]", text)
            unread += g is None
            got = {int(k) for k in re.findall(r"\d+", g[1])} if g else set()
            found, missed, extra = found + len(got & want), missed + len(want - got), extra + len(got - want)
            if not want:
                empty, empty_ok = empty + 1, empty_ok + (g is not None and not got)
    print(f"Picking, {len(rows)} lists: found {found}, missed {missed}, wrongly picked {extra}, nothing fits and said so {empty_ok} of {empty}, unreadable {unread}")


if __name__ == "__main__":
    if "--score" in sys.argv:
        a = sys.argv[sys.argv.index("--score") + 1:]
        score(a[0], a[a.index("--adapter") + 1] if "--adapter" in a else None)
    else:
        r = random.Random(11)
        write("picks.jsonl", [one(r, [t for t in TOPICS if t not in TEST for _ in range(2 if t in WIDE else 1)], NOTHING) for _ in range(int(sys.argv[1]) if len(sys.argv) > 1 else 200)])
        r = random.Random(12)
        write("picks_test.jsonl", [one(r, TEST, NOTHING_TEST, 40) for _ in range(40)])
