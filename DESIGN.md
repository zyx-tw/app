# DESIGN.md

kilo and trip speak Apple's Liquid Glass on every surface: Kilo.app on the Mac, the kilo and trip apps on the iPhone. Read this file before any change to a screen. A change that breaks a rule here is not done.

## Principles

1. **The system's own controls first.** Use the control and the gesture the system already has: a list's swipe actions, the title menu, a confirmation dialog, a sheet, glass buttons. Draw a control only when the system has none, and then draw it in glass.
2. **Glass, not flat gray.** Every control floats on glass (`glassEffect`, `.glass`, `.glassProminent`). Gray fills are for content: bubbles, cards of text, code. A control in a flat gray box looks foreign.
3. **One look across the services.** Spaces, corners and sizes come from ZyxUI (zyx-tw/ui, `swift/Sources/ZyxUI/Tokens.swift`), on the phone and in the Mac's conversation; the Mac's window chrome still uses the constants at the top of `Sources/Desk/Desk.swift` (`inset`, `edge`, `bar`, `gap`, `knob`, `lead`). A screen writes no numbers of its own.
4. **One conversation, two platforms.** The bubbles (`ChatBubble`), the steps of Claude's work (`StepRow`, `StepsRow`, `WorkingRow`) and the composer's card (`ComposerBar`) are one implementation in `Chat/`, built into Desk and into the iPhone app. A change to how the conversation looks goes there, and shows on both. Each platform keeps its own text field and Markdown renderer; the Mac keeps its font (Maple Mono) and text size.
   - A step's line is one short line: the tool's own description, else the path or pattern it took, cut at 30 CJK characters (`ChatMetrics.stepLine`) with an ellipsis. A raw command never shows on the line; it opens behind the step's disclosure (`$ command`, then the output). Steps in a row fold into one line with counts ("Bash 2, Thought").
   - The check and the cross of a step are bold, at the row's size. zyx's mark beside "Thinking" or "工作中" blinks (a 1 second fade, still with Reduce Motion), never turns; its drawn star is as tall as a bold check at the same font and centred where the check is, sized by a hidden check rather than a letter, and its fade animates its own opacity alone, so the conversation around it is not redrawn.
5. **Everything moves.** A row, a tab, a card or a panel that appears or goes away animates in and out (`.transition`, `withAnimation(.snappy)`). Nothing pops.

## Rules

### Shapes

- A one-line control is a capsule, as tall as the bar it sits in.
- A text button is clear glass (`.glass`) with primary-colored text: no blue fill and no blue text, even for the one action on a screen such as sign-in. Only a round button that is on (a route shown) fills.
- A control that may wrap to 2 lines, such as a dialog choice, is a rounded rectangle at `Corner.inner`. A pill does not fit 2 lines.
- The glass button style keeps its pill whatever `buttonBorderShape` says. For another shape, use a plain button with `glassEffect(.regular.interactive(), in:)`.
- A dialog card (the choices Claude Code asks for) is glass like the composer. It is a control, so it does not use a gray card.
- Corners nest: a shape inside a card uses a smaller corner than the card (`Corner.card`, then `Corner.bubble`, then `Corner.inner`).

### Alignment

The owner keeps finding the same 3 faults by eye (12-10). `Tests/DeskTests/LayoutTests.swift` draws the Mac's form, form for secrets, composer and picture message and measures them (`layoutProbe`); alint `concentric-corners` holds the formula.

- An accessory at a row's trailing edge (a check, a chevron, a toggle) sits on the row's vertical middle, not on its first line.
- A status icon at a row's leading edge (a step's check, cross or ellipsis, the Working mark) is centred in one slot two capitals wide (`StatusSlot`): one centre x for every row, and its middle on the capitals' middle of the label's first line. The label starts at one x.
- Text in one block starts at one x: a heading over a list starts at the rows' words, not at the list's edge.
- A corner around a control is concentric with it: outer radius = inner radius + the room between, written `ChatMetrics.concentric(inner, inset:)`. The composer's corner is the send button's radius plus `composerInset`, and the button has the same room on its right and below.
- A choice list is a grouped list, as in System Settings: one rounded block at `Corner.inner` with a line between rows from the words' x, every row at least `Control.field` tall with the same room inside, the last row taking words of the person's own. A picked row takes a wash of the accent color and its check fills. The buttons under it end at the list's trailing edge, the default one rightmost (`FormCard`).

### Text

- Text in a capsule starts clear of its round end: half the capsule's height in (`lead` on the Mac).
- UI copy uses commas, colons or parentheses to separate its parts, never a long dash or a middle dot.
- Labels are verbs or names. No hint text that explains the layout: fix the layout instead.
- Text a person reads uses the system's text styles at their normal sizes. A fixed-width font is for what came from a terminal as code (a command, a diff), never for a question or a sentence, and terminal glyphs that only mean something in color (the `☐` of a question's tabs) are dropped.
- A mark for a picture or a file (`[image 1]` in the field and in a bubble) reads as words: 「圖片1」, 「檔案1」, in the accent color, the send button's blue, in the words' own font and size (`markedWords` in Chat, `PictureMarks.shown` in ZyxKit, the same on the Mac and the iPhone). It is never a badge or a picture. In the Mac's field it is one unit: the caret steps over it and one Backspace takes it with its attachment. The owner rejected the capsule badge.
- What is attached waits above the composer's bar, outside it, as thumbnails 96 points tall on the Mac (12-10: the owner found them too small inside the bar). The field grows a line as soon as composing words in an input method wrap, before they are committed.
- The composer's field grows to `ComposerField.lines` (8) lines on both platforms, then keeps its height and scrolls inside. Words put in from outside the keyboard (voice, a share, a kept draft, history) show their end, the caret's line with the field's room below it (12-19, #353: the owner could not read a long message to its end). `Tests/DeskTests/ComposerScrollTests.swift` and `ZyxUITests/ComposerScrollTests.swift` pin it.
- The composer's round buttons sit concentric in the one-line bar: the same room above, beside and below each (`ChatMetrics.composerInset`), the words' row as tall as a button (`ChatMetrics.send`: 44 on the iPhone, for a finger and as big as the corner button; 32 on the Mac, the system's). The one-line bar is 60 points on the iPhone and 44 on the Mac. Taller, the buttons stay at the bottom with the same room. `ComposerBarTests`, `testTheComposersButtonsSitWithEqualInsets` and `testTheAddButtonTakesATapAtItsEdge` pin it.
- The microphone (iPhone) ends the words' row, inside the bar and without glass of its own, in every state of the composer: held, it listens, the words show in the field as they are said, and they wait there to be changed and sent. It never sends by itself. While it listens the symbol fills in the accent color and an empty field reads 「正在聽」.
- The add button's menu (iPhone) leads with the camera: 拍照, 照片, 檔案. The camera is the system's, full screen. A photo taken waits above the field with the others, so words can join it, and goes when the person sends it.
- A sent picture sits in a bubble like words: with the words sent with it, in the same bubble on top, edge to edge and cut by the bubble's corners, each picture as wide as the bubble; alone, in a bubble of its own (`PhotoMessage`, `PhotoBubble`). Never bare above the bubble: a screenshot with a clear margin still shows the bubble's fill around it.
- Kilo's reaction on the person's bubble is the bare emoji, with no circle or fill behind it.
- Shared chat views (`Chat/`) take every size that differs by platform from one place, `ChatMetrics` (`Chat/Platform/ChatMetrics.swift`), which lists the iPhone, iPad and Mac values side by side; the iPad follows the Mac. A shared view never checks the platform and holds no width, height or gap of its own (alint `chat-per-platform-metrics`). The Mac's bottom gap, bubble width and field height all went wrong when an iPhone number leaked into a shared view.
- The room under the newest message is `ChatEnd` (`ChatMetrics.end`): the gap between 2 speakers on the iPhone, a group's gap on the iPad and the Mac, where the composer's bar already ends the conversation.
- On the iPad and the Mac a bubble is at most a readable line wide, `ChatMetrics.bubble` (600 points, about 36 CJK characters), never a share of the window: long lines are the owner's main reading cost. The conversation and the composer keep the window's full width: Kilo's bubbles hug the left edge, the person's the right. A card or a table is left-aligned on Kilo's side at the same width at most, never stretched across. The owner rejected a centered column.

### Sheets

- A sheet with a few rows is as tall as its rows, measured, not a fixed detent such as `.medium`: empty glass under the last row looks unfinished.

### Lists and actions

- A destructive action on a row is a trailing swipe action, as in Mail, not a long-press menu. It never fires on a full swipe.
- A swipe action shows its icon alone (`.labelStyle(.iconOnly)`); the word stays as the label VoiceOver reads.
- An action on the thing a screen shows lives on that screen: renaming a session is in the title's menu of its conversation, not in the list.
- Show a confirmation only for what cannot be undone, or for a shortcut that is easy to press by mistake. ⌘W on a Kilo.app tab asks first, as a sheet whose default button is Close Tab; the tab's own close button does not ask.
- A mark Claude Code writes in the conversation (a turn the person stopped, a compaction) is a quiet line across, never the person's bubble.
- Words Claude Code writes in Claude's place (`"model": "<synthetic>"`, as "No response requested." after a restart) never show: no one said them. Only an API error it writes so shows.
- The conversation is read again at once when the app comes back to the front or opens from a notification, and, since the newest is at the bottom, a push up past the end reads it again, with a spinner under the last message. Scrolling to the top reads older messages, with a spinner only while there are any; there is no pull to refresh at the top.
- On the iPhone, a long press on a message offers 拷貝 (the whole message) and 選取文字 (a sheet where any part can be selected), as in Messages.
- In Kilo.app, a click on inline code or a code block copies it whole, under a pointing hand, and it flashes green; a drag over inline code still selects part of it.
- A Kilo.app tab shows its close button (an `xmark`) while it is on screen, and the other tabs show theirs on hover, as in Safari. The Kilo tab, the home conversation, is always first and has no close button: ⌘W and a drag leave it where it is.
- An action that types into a Claude Code session runs only while the session waits for nothing (not working, no dialog). Otherwise it says why in an alert.
- Kilo's and Claude's words sit in the same bubble as the person's, on the left, on the Mac and the iPhone: it is a chat between two people. A work tab also shows the steps between the words (tools and thinking) as quiet lines on Claude's side; the home conversation shows none.
- The zyx app shows no tools, tool results or thinking, in a turn or read back later. While Kilo works, one bubble on its side says what it is doing in a few plain words, never a tool's name, command or path. The next action changes that bubble's words in place; Kilo's words, when they come, take that same bubble. A line Kilo writes between tools stays as a bubble of words, with the doing bubble after it.
- The doing bubble's words come from groups in `Sources/ZyxKit/Musing.swift`, one per kind of work (reading, searching, editing and so on), and before any tool, one chosen from the person's last message: a hurry, a photo, a question or a task. Each phrase is Traditional Chinese, a little playful, and ends in 中, with no emoji. Three dots after it come one at a time, with no separate dots beside it. A new group or a new phrase pushes in from below. Within a group a phrase does not repeat until every other has shown, and one stays at most 8 seconds. Pick the group from words and the message's form, never from another model call.
- In the zyx app, Kilo's questions (AskUserQuestion, and a form for secrets) take the composer's place: the bar at the bottom becomes the form in place (`Remote/FormBar.swift`), glass at `Corner.card` like the composer, with the questions, each option as a glass row at `Corner.inner` with a check (a circle for one pick, a square for several), a line for words of the person's own or the system's secure fields, then the skip and send buttons. It comes and goes with `.blurReplace` and `.snappy`, and becomes the composer again once sent or skipped. The conversation never holds a control: only one gray line on Kilo's side of what is asked while it waits, then `<header>：<answer>` or the saved line, read from the transcript, so it survives a restart. The owner rejected the form as a bubble in the conversation.
- On the Mac, the same questions take the dialog card's place as a form (`Sources/Desk/FormCard.swift`): each question with its options, a line for words of the person's own, then Skip and Send. Never a line with the tool's name and Deny and Allow: that is for a tool that asks to run.
- A turn kilod sent again under another account shows once, in both iPhone apps: the account errors and the words sent again give way to one thin line with `換到 <account>` on it, the last account when it changed several times. When every account is at its limit, the error shows as it is.
- At the end of the conversation, the last words sit above the field, never under it: the field's height is the conversation's bottom inset.
- In the zyx app a photo is a bubble too: the person's on the right, Kilo's on the left, with the bubble's corners, filling it with no margin, `Control.photoWidth` wide at most and in proportion. With words, the photo is above them. A tap opens it full screen on black, with a round glass close button always in the corner; a tap or a pull down closes it too, and a pinch or a double tap zooms. Not the system's preview: it hides its close button once the photo shows, and a pull down does not close it.
- The zyx app's bar on top holds nothing of the conversation's: no name, no state, no model, no context button. Only the sidebar button, in the top-left corner (the owner picked it, 12-10), an item of the navigation bar, so it is the same glass circle, size and inset as the back button on a page. The button is the number of tasks that wait on the person (`waiting-loki`), in the accent color, as the Mac's tabs button is, and the menu's lines with no number when none does; a tap opens the sidebar, whose tabs that wait are first, by Kilo's row. The task list from the right is gone (12-19, issue #356, the owner: the list was of no use); the number stayed, since what waits on the person still matters. The bar's soft scroll edge lets the words fade under the status bar and the Dynamic Island, never run into them. The top-right corner holds one more item when the home conversation shows: the Life page's map button (12-20, issue #401).
- The Life page (layout A, the owner picked it 12-20, issues #401, #356): the map over the whole screen up under the status bar, with no title: the navigation bar holds only the system's back button, as the chat's holds only its buttons (a title makes iOS draw an opaque band behind the bar over a map, 12-20); the 7 days' trail in one color (`LifeMap.tint`) and one width (`ChatMetrics.lifeLine`), its age in its opacity alone, faint for 7 days ago to full for now. A leg follows the way taken: the points on the way, else the way Apple Maps finds between its 2 ends (on foot or by car); never a straight line across the map, so a leg with neither is not drawn. Only known places are marked, as emoji stickers like trip.zyx.tw's pins (`EmojiSticker`, `ChatMetrics.lifePin`); a stay with no name has no mark. Today's numbers sit on a glass card at the foot, in 3 equal columns: the rings (steps, exercise, last night's sleep; the line 0.17 of the ring's width, the owner 12-20) with their number and label, a divider, then on foot, by car and resting heart rate under them, column for column, spaced as ui.zyx.tw's stats (`Space.medium` between rows and beside an icon, `Space.section` between columns, `Space.card` around). The card is the map's bottom inset, so Apple Maps' logo and legal link stay in view above it. A number kilo does not have shows as a dash, never as 0. On the Mac the same parts sit in the tabs' column under the tabs, the map `ChatMetrics.lifeMap` tall. Pictures for dev.zyx.tw use the made-up sample city (`LifeSummary.sample`), never the person's data.
- Reuse a control that exists before drawing one: a button in a top corner is a navigation bar item, a round icon button is `RoundButton`, a floating card is `glassCard()`. No new size or token for a control the system or ZyxUI already has; alint rules `top-corner-is-a-toolbar-item` and `swiftui-design-tokens` check it.
- The sidebar is a layer over the whole screen, as in ChatGPT: a drag to the right, or the button, brings it from a blur into focus while the screen behind, its bar and corner button too, blurs and dims, following the finger; a drag to the left or a tap on nothing takes it away. The corner button is part of the screen under the sidebar: it never moves, hides or comes back while the sidebar does. Kilo is the bottom row, by the thumb, and the work tabs stack above it, the most relevant nearest Kilo (waiting on the person first, then by how lately they moved). A row spans the width: the tab's name on the left, a state icon on the right (moving while Claude works, the accent pulsing while it waits on the person, still when idle), in the person's bubble shape and room (`ChatBubble(.person, filled:)`); the tab on screen or the row under the finger fills it. a new tab is a round glass button in the sidebar's bottom-right corner, the corner button's size, on the composer's line: the same bottom and right insets (`bottomBar()`), so its bottom edge is the composer's as the sidebar fades in.
- A page on dev.zyx.tw that Kilo links shows once, as the card under its words: the address leaves the bubble (`ChatScreen.uncarded`).
- On the iPhone, the keyboard leaves on a tap on the conversation, on a drag down, and when a message is sent. A person never needs a trick to see the whole conversation again.
- The zyx app keeps a chat's rhythm, as Messages does (`Sources/ZyxKit/ChatTime.swift`): a quiet centered line with the time (今天上午 10:32, 昨天, a weekday within a week, then the date) above the first message and after a pause of 15 minutes or more, never on every bubble. Bubbles from one side within 3 minutes sit `Space.tight` apart; a change of side or a longer gap is `Space.section`. The time comes from the transcript's own timestamp, through kilod.
- Bubbles from one side close together are a run, as in Messages (`ChatRun`, in `ChatBubble`): they sit `Space.tight` apart, the corners on the side of the message's edge facing the neighbouring bubble are `Corner.inner`, every other corner `Corner.bubble`. On the Mac a run is the same kind of row in a row; on the iPhone, the same side within 3 minutes.
- Kilo may react to the person's message instead of a reply of no substance: one of 🫡 👀 🫠, in a round badge on the bubble's bottom corner toward the middle (`ReactionBadge`, `chatReaction`), popping in with a spring. Kilo writes it as a `kilo` block `{"type": "react", "emoji": "🫡"}`; `Reaction` in ZyxKit moves it onto the person's last message, on kilod and on the Mac, and the block never shows. A reaction alone pushes no notification.
- On the iPhone a new bubble of Kilo's pops in: it grows from its corner (0.85 to 1, a spring) and fades in, each one 0.08 seconds after the one before it when several come at once, with one light haptic tap. A reaction taps too. Reduce Motion keeps the fade alone.
- In the zyx app the person's bubbles are a light blue wash (`Color.blue.opacity(0.16)`) with the usual ink, and Kilo's stay gray (`.fill.tertiary`), so the sides read apart at a glance. The owner picked it over solid blue and coral.
- A bubble is as wide as its words, up to the widest a bubble may be: a short line gets a short bubble, on either side.
- The words sit as far from a bubble's top and bottom edges as from its sides, to the eye: `Space.large` at the sides, `Space.medium` above and below, since a line's own height adds the rest.
- The blocks of one message (paragraphs, a list, a table, code, a quote) sit `ChatMetrics.blockGap` apart: the room between 2 lines and about 0.7 of a line more, so each paragraph reads as one; items of one list sit `ChatMetrics.itemGap` apart, and lines of one paragraph keep their line spacing. The person's bubble does the same at each blank line (`ChatParagraphs`), on the iPhone and the Mac. No room is added above the first block or below the last. The owner saw 5 paragraphs read as one block (12-19).
- The person's message shows the moment they send it, as their bubble at the end, photos above words, before any doing bubble: the order is always their message, then the doing bubble, then Kilo's words. The phone draws it itself until the conversation holds it; then the conversation's row takes its place, with no second bubble and no flash, and a sent photo is not fetched again. A message that did not go stays, with 沒送出 under it, a retry and a delete, as in Messages. It survives closing the app (its words; a file waits in the field), and goes again by itself once the host answers again or the app comes back to the front.
- One order, the host's, on the Mac and the iPhone (12-16, the owner: "isn't there one truth?"). A message on its way is last, under whatever Kilo says meanwhile, and takes the host's place for it once the host holds it, by the id it was sent with; no clock of this device ever puts it among the host's rows. One that did not go, or that nothing was heard of for 2 minutes on the Mac, says so under it with a retry and a delete (`NotSentRow`, in `Chat/`).
- The conversation is never a black screen (issue #428): while it loads, a spinner; when it cannot be read, 讀不到聊天記錄; read with nothing to show, 沒有訊息 with 重新讀取. A read that answers with nothing leaves the rows on screen.
- Every item in the conversation's list has an id of its own for as long as the window is open. Two items with one id draw an old message in a new one's place and leave the end under the composer (#302).
- Sending a message shows the end of the conversation at once, wherever the person had scrolled to. While the end is on screen, the conversation follows what arrives, a new message or one that grows as it is written; scrolled back, it stays where the person is reading. Only the person's own scrolling takes them away from the end: a message that arrives while their fingers are on the trackpad or the screen, at the end, is shown when they let go, never left under the composer (#302).

### Pages

- A page Kilo links on dev.zyx.tw (`https://dev.zyx.tw/<id>`) gets a card under its words, on Kilo's side: a gray card at `Corner.bubble` with the page's title and its address, and a chevron. A tap opens the page.
- A swipe to the left on the conversation opens the Life page, as the next screen; the system's swipe from the left edge comes back (the owner, 12-20). A page Kilo linked opens from its card alone. Nothing says so on screen.
- A page is drawn by ZyxUI (zyx-tw/ui): `article`, `compare` and `table` natively, in the system's text styles under a large title, `deck`, `canvas` and `blank` in a web view. Its text blocks use `MarkdownText`, so a page reads like the chat.
- In `compare`, the options sit side by side, one per screen on the phone, and a swipe moves to the next. The pick carries a "recommended" label (in the app's language) and an outline.

### Motion

- Insertions and removals in a list animate: assign the new list inside `withAnimation(.snappy)`, and remove a row at once when the person removes it, without waiting for the server.
- Use `.snappy` for state changes and a spring for things that arrive (a message, a tab). Respect Reduce Motion.

### The Mac window

- The window is rounded at all 4 corners from its first frame: it is see-through glass before it is shown.
- Until kilod tells the tabs, the window shows only the zyx mark, breathing, in its middle (`Breathing`); it fades out once the first tab is there. Never an empty window.

### Panels on the Mac

- A panel is a glass card over the conversation (`Sheet` in `Sources/Desk/Sheet.swift`), never a stock sheet. Its rows are `Card`, its actions `Pill` and `Switch`, its pages `Pages`, its fields `Field`.
- Escape closes the topmost thing first: a panel, then the find bar.

## Mac window

- The tabs are a column floating over the window's right (`TabsColumn`, `Sources/Desk/Sidebar.swift`), never a tab strip: the conversation keeps its width under it; the column is see-through glass (`.ultraThinMaterial`, as `TopFade`) whose blur fades out to the left over `ChatMetrics.tabsFade`, so it has no edge (12-11, the owner). It ends above the composer, whose whole bar stays in front and takes every click (`Tabs.bar`). It comes in from the right with the one button in the window's top-right corner and ⌃⌘S (View > Toggle Sidebar); the window remembers whether it shows. The button is the phone's number (`TabsButton`, 12-16, issue #305; it counted work tabs before): the tasks that wait on the person, in the accent color, or the system's sidebar icon when none does. The window's buttons stand alone on the left, with nothing beside them (12-11, the owner). Hidden, the window is the conversation alone.
- One setting moves them: View > Tabs on Top (`desk.tabsOnTop`, off by default; issue #430, for someone who builds the app for themselves). The tabs then sit in one row under the window's top bar (`TabsRow`), and the conversation starts under it: each tab a glass capsule `tab` tall holding what a row of the column holds, the one on screen washed in the accent color, the others' close button on hover, as in Safari; they share the row between `tabNarrowest` and `tabWidest` and scroll past it, with New Tab as a round glass button after them. The column starts closed; ⌃⌘S and the corner button, still a toolbar item, open it. The owner's window keeps the column.
- A row is the phone's row in the system's list: the tab's name on the left, `TabStateIcon` on the right (shared with the phone), Kilo's face (`DeskAvatar`, from kilod) on Kilo's row. It reads top to bottom with Kilo first, in ⌘1, ⌘2 order; the phone's bottom-up order is for the thumb. New Tab is the last row of the list and ⌘T.
- The column lists no tasks (12-19, issue #356: the task list is gone on both); the Life page sits in its place, under the tabs (issue #401). A tab whose task waits on the person shows waiting, and the button counts those tasks; kilod's `{"board": true}` is read on each change of the tabs, every 5 seconds while the column shows and every 30 while it is hidden, and kept only when it changed.
- ⌘1 to ⌘9 show that tab, ⌘1 Kilo; ⇧⌘[ and ⇧⌘] step. The Window menu lists the open tabs by name, as Terminal lists its windows: each with its ⌘ digit up to 9 and a check on the one on screen, made again each time it opens.
- The title bar is see-through and has no band or line: what scrolls under the window's buttons blurs in by degrees (`TopFade`, `ChatMetrics.topFade`), as the phone's conversation fades under its bar. The system's own edge drew a hard band in this window, so it is off here.
- A tab's state icon stays still on the Mac (`ChatMetrics.stateIconMoves`): a repeating symbol effect in the always-open sidebar kept the app at 10 to 15% CPU while idle. Anything that moves on its own is checked against idle CPU first.

## Avatar

Kilo has a face, a character in the state Kilo is in, drawn as it is: no circle, plate or mask of the app's own (its bundle brings its transparency). Nothing sits in the middle of the top, on the iPhone or the Mac: no face and no name (issue #390, 12-19, the owner; before it the iPhone showed the face with its name in a pill there, as Dot sits in ChatGPT, and a tap changed the face). The sidebar's button in the top-left corner is the menu's lines (`text.alignleft`), not the face. The face leads the Kilo row of the sidebar, small, on the phone and on the Mac, and shows nowhere else. A new character, or a photo as the face, is a message to Kilo, which sets it through kilod (the avatar skill, zyx plugin); the app has no control for it.

- One avatar is a folder kilod keeps (`AvatarStore`, `avatar/` in its state folder): `manifest.json` (`AvatarManifest`, v 1) and the files it names. Its `states` are `idle`, `working`, `waiting` and `sleeping`; each has a `still` (a square PNG of 1024). `cutout: true` marks a character with real transparency, drawn as it is with no circle, plate or mask (`KiloFace`); without the flag, a still whose corner is clear counts as one too; `pixel: true` scales it with no smoothing. Without `cutout` the still is a photo, in a circle of `background` and later a `loop` (a square MP4 of 512, 2 to 4 seconds, its first frame the still). Only `idle.still` must be there; any other state falls back to it. A picked photo is an avatar of one `idle` still, the photo's middle square.
- The state follows Kilo's conversation (`AvatarManifest.state`): waiting on the person, working (a background task too), idle, and sleeping after half an hour with nothing.
- With no avatar the face is the zyx mark, white in a black circle.
- Step 1 (now) draws each state's still. Step 2 plays each state's loop in the header, as a leaf of its own, paused when off screen, when the app is inactive and when motion is reduced, the still until it is ready; it is checked against idle CPU before it ships. Then the notification takes the face as its sender's picture.
- kilod answers it on `GET /avatar`, `GET /avatar/<file>`, `POST /avatar` (a photo), `DELETE /avatar`, and the socket's `avatar`, `avatar_set`, `avatar_file` and `avatar_reset`.

## Performance

The app stays out of the way while the person reads. Budgets, on the Mac's made-up 600-row sample with five tabs at
work (`ZYX_DESK_SAMPLE=perf`, `ZYX_DESK_TYPE`, `ZYX_DESK_STREAM`), checked in CI by `scripts/desk-perf-check.sh`:

| What | Budget | 12-10, Mac Studio |
| --- | --- | --- |
| The conversation's rows drawn again while idle or typing | 2 | 0 |
| CPU while idle, window open | 5% | 1.3% |
| CPU while typing 10 letters a second | 15% | 6.6% |
| Rows walked while a reply streams | 5 in all (none per piece) | 2 |
| AppKit text layouts while a reply streams | 50 | 8 |
| CPU while a reply streams 20 pieces a second | 35% (target 10%, #207) | 17.8 to 18.5% (workbench M2) |
| Memory | 150 MB | 39 MB |
| The app's binary | 12 MB | 7 MB |

- Nothing moves for ever while the person only reads: a repeating effect says when it runs (`isActive:`), and the
  Mac's sidebar state icons stay still (alint `mac-still-repeating-effects`).
- What is typed, found or opened leaves the rows alone: they are their own view (`ChatRows`), which reads the session
  only.
- A reply being written changes `LiveWords` only, read by its bubble alone (`ReplyWords`), never `Session.rows`; its
  last paragraph is SwiftUI text until it is done (`LiveInline`), then the selectable `Inline`. Its letters catch up
  every 48 ms (`Streamed.tick`), at the pace 16 ms ticks had: each step redraws the reply.
- A finished row's reaction and `@Loki` are parsed once (`RowView.splitOnce`), not on every piece.
- Reading `NSTextView.layoutManager` turns that view to TextKit 1 for good (checked 12-10 on macOS 27): `Field.height`
  and `CopyTextView`'s click do, so those views run TextKit 1.
- A list from the host that did not change is not written again: every write to an observed property updates the views
  that read it, even when the value is the same.

## Checking a screen

- On the phone, run it in the simulator with `-readOnly YES -remoteSample YES -lastService remote` in dark mode, and look at a screenshot of every state the change touches.
- On the Mac, capture Desk's window only (`screencapture -l <window id>`), never the whole screen.
- Compare with the system's own apps (Mail, Messages, Files, Safari). If the change looks different from them for no reason, it is wrong.
