"""Made-up file names for things people have at home but don't put on the web: photos, statements, IDs, own projects.
None of them are anyone's real files. "?" marks names that really aren't enough."""

PEOPLE = "Maya Liam Priya Noah Sofia Ethan Aisha Lucas Hana Diego Emma Arjun Chloe Omar Grace Kenji".split()
LAST = "Carter Nguyen Patel Johnson Kim Garcia Brown Singh Lopez Miller Okafor Rossi".split()
BANKS = ["Wells Fargo", "Bank of America", "Capital One", "Chase", "Discover", "Citi", "Ally", "US Bank"]
SHOPS = ["Amazon", "Best Buy", "Target", "IKEA", "Costco", "Home Depot", "Etsy", "Apple", "Uber", "Nike"]
FIRMS = ["Boeing", "Starbucks", "Deloitte", "Northwind", "Contoso", "City Hospital", "Harbor Cafe", "Summit Labs"]
TOPICS = ["Photosynthesis", "World War 2", "Linear Algebra", "Cell Biology", "Macbeth", "Supply and Demand", "Recursion", "Organic Chemistry", "Civil Rights", "Integrals"]
CODES = ["MATH 124", "CHEM 142", "ENGL 101", "PHYS 114", "BIO 180", "CSE 143", "HIST 210", "STAT 220"]
PLACES = ["Paris", "Yosemite", "Tokyo", "Goa", "Seattle", "Cancun", "Lisbon", "Chicago"]
THINGS = ["Phone Stand", "Desk Lamp", "Drone Frame", "Cable Clip", "Chess Set", "Bike Mount", "Planter"]
APPS = ["Budget App", "Recipe App", "Fitness Tracker", "Weather App", "Study Timer", "Portfolio Site"]
MONTHS = ["January", "March", "April", "June", "August", "October", "December"]

P, D = "PDFs", "Documents"
SETS = {
    "School": [(P, "{code} Homework {n}"), (D, "{topic} Essay Draft {n}"), (D, "{code} Lab Report {n}"), (P, "{topic} Lecture Slides"), (D, "{topic} Notes"),
               (P, "{code} Midterm {n} Review"), (D, "Group Presentation {topic}"), (P, "{first} {last} Unofficial Transcript"), (D, "College Essay {first}"),
               ("Photos", "{code} Whiteboard {n}"), ("Screenshots", "{topic} Practice Problem {n}"), ("Code", "{code} Assignment {n}"), ("Videos", "{code} Lecture Recording {n}")],
    "Work": [(P, "{first} {last} Resume"), (D, "{first} {last} Resume {firm}"), (D, "Cover Letter {firm}"), (P, "{firm} Offer Letter"), (P, "{firm} Employee Handbook"), (D, "Interview Prep {firm}"),
             (D, "Shift Schedule {month}"), (P, "{firm} Onboarding Checklist"), (D, "Weekly Team Meeting Notes"), (P, "{firm} Non Disclosure Agreement Signed"), (D, "Reference List {first}"), (D, "Internship Weekly Report {n}")],
    "Money": [(P, "{bank} Statement {month}"), (P, "{shop} Receipt {month}"), (P, "Electric Bill {month}"), (P, "Pay Stub {month}"), (P, "W2 {firm}"), (P, "Tax Return {first} {last}"), (P, "{shop} Order Confirmation"),
              (D, "Monthly Budget {month}"), (P, "Car Insurance Bill {month}"), (P, "Internet Bill {month}"), (P, "{shop} Return Refund"), ("Screenshots", "Venmo Payment to {first}"), (P, "Student Loan Payment Plan")],
    "Personal": [(P, "{first} Passport Scan"), (P, "Drivers License {first} {last}"), (P, "Apartment Lease Signed"), (P, "Flight Itinerary {place}"), ("Photos", "{place} Trip {n}"), ("Photos", "{first} Birthday Party {n}"),
                 ("Photos", "Family Dinner {month}"), (P, "Vaccination Record {first}"), (P, "Birth Certificate {first} {last}"), (P, "Hotel Reservation {place}"), ("Videos", "{first} Graduation Day"), (D, "Grandma Cookie Recipe"),
                 (P, "Dentist Appointment Form"), (P, "Car Registration Renewal"), ("Photos", "Our Dog {n}"), (D, "Packing List {place}"), (P, "Visa Application {first} {last}"), (D, "Wedding Guest List")],
    "Projects": [("Design", "{thing} v{n}"), (P, "{app} Pitch Deck"), (D, "{app} Feature Ideas"), ("Design", "{app} Logo Concepts"), ("Videos", "{first} Portrait Shoot Edit {n}"), ("Photos", "{app} Wireframe {n}"),
                 (D, "Short Film Script Draft {n}"), ("Code", "{app} Main"), (P, "{thing} Assembly Drawing"), ("Videos", "Travel Vlog Rough Cut {n}"), (D, "{app} Business Plan"), ("Screenshots", "{app} Home Screen Mockup")],
    "?": [(P, "Form Signed"), (P, "Letter {month}"), (D, "Notes {n}"), (D, "Important Stuff"), (P, "{first} {last}"), (D, "List for {first}"), (P, "Application Form {n}"), (D, "Ideas {month}"), (P, "Agreement Copy"), (D, "Summary {n}"),
          (P, "Part {n} Revised"), (D, "Questions {n}"), (P, "Information Packet"), (P, "Report {month}"), ("Photos", "{first} {n}"), ("Videos", "Clip for {first}"), (D, "Plan {month}"), (P, "Confirmation {n}"), (P, "Instructions"), (D, "Table {n}"),
          ("Screenshots", "Chat with {first}"), (P, "Request Form"), (D, "Reading List"), (P, "Schedule {month}"), (D, "Meeting {first}")],
}


def personal_names(rng, count):
    """[(type, title, category, site)]"""
    out, seen = [], set()
    share = {"?": 0.25}
    for b, forms in SETS.items():
        want = int(count * share.get(b, 0.15))
        for _ in range(want * 5):
            if want == 0:
                break
            kind, t = rng.choice(forms)
            t = t.format(first=rng.choice(PEOPLE), last=rng.choice(LAST), bank=rng.choice(BANKS), shop=rng.choice(SHOPS), firm=rng.choice(FIRMS), topic=rng.choice(TOPICS),
                         code=rng.choice(CODES), place=rng.choice(PLACES), thing=rng.choice(THINGS), app=rng.choice(APPS), month=rng.choice(MONTHS), n=rng.randint(1, 14))
            if (kind, t) not in seen:
                seen.add((kind, t))
                out.append((kind, t, b, ""))
                want -= 1
    return out
