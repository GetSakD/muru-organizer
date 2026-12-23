#!/usr/bin/env python3
"""Which way of asking makes the AI pick the right files for a request? Made-up lists. Needs mlx-lm: python3 tests/picks.py MODEL-FOLDER"""
import json, re, sys, time
from mlx_lm import load, generate
from mlx_lm.sample_utils import make_sampler
MODEL = sys.argv[1]
L1 = """Chase Bank Statement | Documents Money | scan0012.txt | Chase Bank statement, account ending 4411, balance 1,204.55
Wells Fargo Statement November | Documents Money | stmt_nov.txt | Wells Fargo monthly statement November, deposits and withdrawals
W-2 Tax Statement 2025 | Documents Money | w2-2025.txt | Form W-2 Wage and Tax Statement 2025
Homework 3 Laplace Transforms | Documents School | hw3 final.txt | MATH 207 homework 3: Laplace transforms
Lab Report Pendulum Motion | Documents School | lab report.txt | PHYS 141 lab report on pendulum motion
Gatsby Essay Draft 2 | Documents School | essay_draft2.txt | English essay about The Great Gatsby, second draft
Resume 2026 | Documents Work | Resume 2026.txt | Resume. Education, experience, skills
Cover Letter Acme | Documents Work | cover letter acme.txt | Dear hiring manager, I am applying for the internship
Residential Lease Agreement | Documents Personal | lease.txt | Residential lease agreement between landlord and tenant for the apartment
Chicken Curry Recipe | Documents Personal | recipe.txt | Chicken curry recipe: onions, garlic, coconut milk
Meeting Notes October | Documents Work | meeting notes oct.txt | Meeting notes with the client, action items for the team
Contract Acme | Documents Work | contract acme.txt | Consulting contract with Acme Corp, scope of work and payment
Syllabus | PDFs School | syllabus.pdf | 
Worksheet | PDFs School | worksheet.pdf | 
IMG 2041 | Photos Personal | IMG_2041.jpg | 
IMG 2042 | Photos Personal | IMG_2042.jpg | 
Beach | Photos Personal | beach.jpg | 
Song | Music Personal | song.mp3 | 
Notes | Zips Personal | notes.zip | 
Clip Huge | Videos Personal | clip huge.mp4 | """.split("\n")
L2 = """Passport Scan | PDFs Personal | scan_004.pdf | Passport, given names, date of expiry, nationality
Flight Confirmation Lisbon | PDFs Personal | eticket.pdf | Booking reference, departure, arrival Lisbon, seat 14C
Hotel Booking Lisbon | PDFs Personal | reservation.pdf | Check-in, check-out, hotel, 3 nights, city tax included
Dentist Invoice | PDFs Money | invoice 88.pdf | Dental cleaning, amount due, patient, insurance
Blood Test Results | PDFs Personal | results.pdf | Hemoglobin, cholesterol, reference range, laboratory
Electricity Bill September | PDFs Money | bill_sept.pdf | kWh used, amount due, service address
Phone Bill October | PDFs Money | bill (3).pdf | Monthly plan charges, data, amount due
Car Insurance Policy | PDFs Personal | policy.pdf | Vehicle, coverage, deductible, premium
Oil Change Receipt | PDFs Money | receipt 12.pdf | Synthetic oil, filter, mileage, total
Wedding Guest List | Documents Personal | guests.xlsx | Name, table, plus one, dietary
Wedding Budget | Documents Money | budget v2.xlsx | Venue, flowers, catering, photographer
Seating Chart | Documents Personal | chart.docx | Table 1, table 2, head table, bride and groom
Apartment Floor Plan | PDFs Personal | plan.pdf | Bedroom, kitchen, bath, square feet
Rent Receipt March | PDFs Money | rent.pdf | Rent received for apartment 5B, March
Guitar Chords Wonderwall | Documents Personal | chords.txt | Em7 G Dsus4 A7sus4
Workout Plan | Documents Personal | gym.docx | Squats, bench press, rest day
Marathon Training Schedule | PDFs Personal | 16weeks.pdf | Long run, tempo, taper, race day
Banana Bread | Documents Personal | bb.txt | Flour, ripe bananas, butter, bake at 350
Grandma Lasagna | Documents Personal | lasagna.txt | Ricotta, noodles, sauce, layers
Vaccination Record Dog | PDFs Personal | vet.pdf | Rabies, canine, veterinarian
Adoption Papers Dog | PDFs Personal | adoption.pdf | Shelter, dog, adopter signature
Lisbon Tram | Photos Personal | IMG_5511.jpg | 
Kids Birthday | Photos Personal | IMG_5533.jpg | """.split("\n")
L3 = """Quarterly Sales Report Q3 | PDFs Work | q3.pdf | Revenue by region, growth, forecast
Sales Pitch Deck | Documents Work | deck_final.pptx | Problem, solution, pricing, customers
Client Invoice 1042 | PDFs Money | inv1042.pdf | Bill to Northwind, net 30, total
Client Invoice 1043 | PDFs Money | inv1043.pdf | Bill to Contoso, net 30, total
Job Offer Letter | PDFs Work | offer.pdf | We are pleased to offer you the position, salary, start date
Pay Stub October | PDFs Money | paystub.pdf | Gross pay, deductions, net pay
Performance Review | Documents Work | review.docx | Goals, strengths, areas to improve
Team Offsite Agenda | Documents Work | agenda.docx | Morning session, lunch, team activity
Biology Chapter 4 Notes | Documents School | ch4.docx | Mitosis, cell cycle, prophase
Chemistry Lab Safety | PDFs School | safety.pdf | Goggles, fume hood, acids
History Midterm Study Guide | Documents School | guide.docx | Causes of World War I, treaties
Calculus Problem Set 5 | PDFs School | pset5.pdf | Integrals, substitution
Calculus Exam Solutions | PDFs School | sol.pdf | Exam 2 solutions, limits, derivatives
Spanish Vocabulary | Documents School | vocab.txt | la mesa, el perro, correr
Scholarship Application | Documents School | app.docx | Personal statement, GPA, recommendation
Property Tax Notice | PDFs Money | notice.pdf | Assessed value, parcel, due date
Tax Return 2024 | PDFs Money | 1040.pdf | Form 1040, adjusted gross income, refund
Donation Receipt | PDFs Money | donation.pdf | Tax deductible, charity, thank you
Investment Summary | PDFs Money | portfolio.pdf | Stocks, bonds, dividends, account value
Raspberry Pi Setup | Documents Projects | pi.md | ssh, flash the sd card, gpio
Drone Parts List | Documents Projects | parts.txt | Motors, ESC, frame, propellers
Robot Arm Wiring | Design Projects | wiring.png | 
Short Story Draft | Documents Personal | story.docx | The lighthouse keeper woke before dawn
Poem Collection | Documents Personal | poems.docx | Autumn, river, silence""".split("\n")
# groups as people say them, and the right lines (1 = first). "?" lines may go either way
C = [
 (L1, {"bank papers": [1,2], "tax stuff": [3]}, []),
 (L1, {"essays": [6], "homework": [4], "meeting notes": [11], "contracts": [12]}, [5, 9, 14]),
 (L1, {"apartment": [9], "job application papers": [7,8]}, []),
 (L1, {"taxes": [3]}, []),
 (L1, {"recipe": [10], "bank": [1,2]}, []),
 (L1, {"school stuff": [4,5,6], "work stuff": [11,12]}, [7,8,13,14]),
 (L1, {"homework": [4], "gatsby thing": [6], "lab reports": [5]}, [14]),
 (L1, {"beach photo": [17]}, []),
 (L1, {"lease": [9], "contract": [12], "homework 3": [4], "lab report": [5], "gatsby essay": [6]}, []),
 (L2, {"trip to lisbon": [2,3,22], "medical stuff": [5], "bills": [6,7]}, [4,1,20,14]),
 (L2, {"wedding": [10,11,12], "recipes": [18,19], "dog papers": [20,21]}, []),
 (L2, {"apartment": [13,14], "car": [8,9]}, []),
 (L2, {"workout and running": [16,17], "music": [15]}, []),
 (L2, {"passport": [1]}, []),
 (L2, {"scuba diving": []}, []),
 (L2, {"receipts": [9,14]}, [4]),
 (L3, {"invoices": [3,4], "tax stuff": [16,17], "math": [12,13]}, [18]),
 (L3, {"job papers": [5,6,7], "school stuff": [9,10,11,12,13,14,15], "robotics projects": [21,22]}, [1,2,8,20]),
 (L3, {"things i wrote": [23,24], "exams": [11,13]}, [9,15,7]),
 (L3, {"investments": [19], "languages": [14]}, []),
 (L3, {"drone": [21]}, []),
 (L3, {"sales": [1,2]}, [3,4]),
]
model, tok = load(MODEL)
sampler = make_sampler(temp=0.0)
def ask(p, n=220):
    ids = tok.apply_chat_template([{"role": "user", "content": p}], add_generation_prompt=True, enable_thinking=False)
    return generate(model, tok, prompt=ids, max_tokens=n, sampler=sampler, verbose=False)
def num(lines): return "\n".join(f"{i+1}. {l}" for i, l in enumerate(lines))
def A(lines, groups):                       # today: one question for each group
    out = {}
    for g in groups:
        s = ask(f'''A person said: "the files about {g}"
Which of these items do they mean? Their folder, file type and dates were already checked, so only judge what each item is about: {g}
Each line is: number. what it is | category | first name | words from inside

{num(lines)}

Reply with ONLY a JSON array of the numbers that match, for example [2, 5]. If none match, reply [].''')
        m = re.search(r"\[([\d\s,\"]*)\]", s); out[g] = [int(n) for n in re.findall(r"\d+", m.group(1))] if m else []
    return out
def grouped(rules):
    def f(lines, groups):
        names = "\n".join(f"{chr(65+i)} = {g}" for i, g in enumerate(groups))
        s = ask(f'''Files on a computer. Each line is: number. what it is | category | first name | words from inside

{num(lines)}

A person wants these groups of files:
{names}

{rules}
Reply with ONLY JSON: for each letter the numbers of its files, for example {{"A": [2, 5], "B": []}}.''')
        out = {}
        for i, g in enumerate(groups):
            m = re.search(rf'"{chr(65+i)}"\s*:\s*\[([\d\s,\"]*)\]', s); out[g] = [int(n) for n in re.findall(r"\d+", m.group(1))] if m else []
        return out
    return f
B = grouped("Which files are in each group? A file is in a group only if it really is one of those, not because it's similar or in the same category. Most files are in no group. A file is in one group at most.")
CC = grouped("Go through the files one by one. Put a file in a group only if the person would be surprised not to find it there. A bank statement isn't a tax paper, and a lease isn't a bank paper. Files that fit no group are left out, and a group can be empty.")
def D(lines, groups):                       # a letter for each file
    names = "\n".join(f"{chr(65+i)} = {g}" for i, g in enumerate(groups))
    s = ask(f'''Files on a computer. Each line is: number. what it is | category | first name | words from inside

{num(lines)}

A person wants these groups of files:
{names}
0 = none of these

Which group is each file in? Most files are 0. A file is in a group only if it really is one of those, not because it's similar.
Reply with ONLY one line for each file: number and letter, for example 1 0''', 260)
    out = {g: [] for g in groups}; keys = list(groups)
    for n, l in re.findall(r"^\s*(\d+)[.:]?\s+([A-Z0])\b", s, re.M):
        if l != "0" and ord(l) - 65 < len(keys): out[keys[ord(l) - 65]].append(int(n))
    return out
for name, f in [("A today", A), ("B grouped", B), ("C grouped, examples", CC), ("D letter for each", D)]:
    wrong = missed = perfect = 0; t = time.time(); notes = []
    for lines, groups, maybe in C:
        got = f(lines, groups); bad = []
        for g, want in groups.items():
            extra = [n for n in got[g] if n not in want and n not in maybe]; lost = [n for n in want if n not in got[g]]
            wrong += len(extra); missed += len(lost)
            if extra or lost: bad.append(f"{g}: extra {[lines[n-1].split(' | ')[0] for n in extra if n <= len(lines)]} missed {[lines[n-1].split(' | ')[0] for n in lost]}")
        perfect += not bad; notes += bad
    print(f"\n### {name}: {perfect} of {len(C)} right, {wrong} wrong files, {missed} missed, {time.time()-t:.0f}s"); print("\n".join(notes)); sys.stdout.flush()
