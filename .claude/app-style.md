# How these apps are built

The owner has the idea and the taste. The team does the engineering. These rules are for every app, and the repository's own rules win where they differ.

## Before building

- Say in one sentence who it is for and which moment it fixes. If nobody can name that moment for a new app, ask.
- Look at how popular apps of the same kind do it. Take what works, without copying.
- Show a new name only after checking app stores, the web, trademarks and web addresses. It must not be taken or close to a known one.
- Read a casual message for its meaning, say how you read it, and start.
- For a big change, write a short spec: what was asked, what exists today, the new design, its parts, the tests, and what is left out. Build and release one part at a time.

## How the app works

- One box first. Ask what the person wants, then show every option side by side and let them pick. Don't make them choose a mode or a tab before they know which one they need.
- Plain language is understood exactly: do every part of a request, add nothing, drop nothing.
- Use the gesture people expect, such as touch and hold, drag or swipe, instead of an extra button.
- Fewest taps. When the app has what it needs, it goes ahead without a "Go" button. The exception is anything that moves, renames or deletes people's things: that shows a plan, waits for a yes, and can be undone.
- Nothing jumps. Things keep their size, the keyboard covers nothing, and no screen appears by surprise.
- Answer the real question on screen. Mark estimates and old data as such, and never promise what the app can't keep.
- Treat similar things equally. Don't make one kind an afterthought.
- Load data only when someone asks for it or the screen needs it. No loading ahead.
- Sharing is a choice, never automatic.

## How it looks

- Smooth, clean, slim and calm, with the same spacing, corners and type on every screen.
- Motion has a purpose: things slide to where they go, and buttons give under the finger. Reduce Motion turns it off. Anything to read stays long enough to read.
- Any accent colour, in light and dark, always readable. Changing the colour doesn't change the font. People can choose the font and text size.
- On a phone it fills the whole screen. Tap areas are at least 44 px. It works with a screen reader, a keyboard and large text.
- Plain words in every label. An error says what happened and what to do next.

## Engineering

- For phones, a web app that installs on the Home Screen, checked on iPhone first and then Android. For a computer, a native app.
- Plain code, few or no libraries, and no build step when possible.
- Speed first, then intelligence. Consider running AI on the person's own computer.
- Free plans first. Write down each limit, cache, and add a cap before the limit is reached. Say when something will start to cost money.
- Keys and secrets never go in code, in a chat or on a phone. The owner types them into the service.
- Have a backup for each outside service. When one breaks, find the cause and fix it before you suggest a replacement.
- Keep the old version one switch away when something big is replaced. When another version is asked for, make it beside the old one.
- Change exactly what was named and leave the rest alone.
- When one bug is reported, look for others of the same kind and fix the cause.

## Testing

- Walk through the real flows from start to end, in light and dark and with large text. For phones, also at iPhone and Android sizes, with location off and with a slow network.
- Did anything that worked before go missing? Are the results right? Does it contact a service when nobody asked?
- For a stress test, try to break it, then list problems as big, medium and small, then ideas to make it better. For "pure testing", change nothing.
- Say what couldn't be tested, such as a real phone.

## Shipping

- Small releases, each with a version number and a plain list of what changed. Follow the repository's release rules.
- Check that the live version is the new one before you say it is out.
- Keep one handoff file for apps that use outside services: the services, what failed and why, open items, and how to ship.

## Ask first, every time

- Changing who can see the code or the app, or giving out its link.
- Spending money or signing up for anything.
- Deleting anything, or anything that can't be undone.
- Clicking, opening or closing things on someone's computer.
- Using a company's or agency's name in a way that makes the app look official.

Make ordinary technical choices yourself, and say what you chose.
