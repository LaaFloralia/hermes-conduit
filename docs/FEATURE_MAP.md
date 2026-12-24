# Feature map

Features that have siblings: other screens, voice modes or notifier pieces
that must do the same thing. A change that reaches one sibling and not the
others leaves a gap that users find later. Each entry lists the siblings,
where their code lives, the rulings that decide how they behave, and the gaps
already known.

Before changing a feature, read its entry and put every sibling on the plan.
In the PR, say for each sibling whether it's done, not needed (and why), or
left as a gap, and update the entry in the same PR. Nobody tends the map
separately: a feature with siblings and no entry gets one in the PR that
changes it, and a fix that brings a sibling in line with a change it missed
adds that sibling to the entry. A refactor that changes no behavior and no
user-facing or model-facing text has no siblings and needs no new entry; if it
moves code an entry's Code lists, it updates those paths and the Checked line.
[CONTRIBUTING.md](../CONTRIBUTING.md) has the rules.

An entry holds the current state only; history stays in the PRs it cites.
Keep each to about a screen, and split one that grows past that. Every entry
has Siblings, Code, Rulings, Open gaps and a Checked line (the date of the
last check against the code, and the PR that checked it; an entry seeded from
main may name a commit). `scripts/check-feature-map.py` runs in CI: it checks
that shape, that every path in backticks exists, and that an entry a PR adds
or edits names that PR on its Checked line (on a PR into `pulse` or
`linked-rooms` that merges main, one main changed since that branch last took
it that matches main's copy came in with main). A path that starts with
notifier/ is in
[hermes-conduit-notifier](https://github.com/kaishi00/hermes-conduit-notifier),
checked against its main.

**Sibling sets.** Most entries draw on these. A change to one member is
checked against the rest, and where one can't follow, the PR says so and the
maintainer decides (2026-10-20).

- Voice modes: Classic (hands-free on a speech server too), Gemini Live, Qwen Live, Grok
  Live, GPT-Live, Local Live (agent mode, and Hermes turns).
- Where a call runs: the phone's call screen, the minimised call bar,
  CarPlay, a call from Hermes (CallKit, locked phone), the Apple Watch.
- Phone features: reminders, calendar, alarms and timers, contacts, health,
  location.
- Chat surfaces: chats, project chats, Bot Chat, group rooms.
- Text that describes a behavior: Settings captions, the briefings and tool
  results models read, the notifier's tool descriptions and skills,
  README.md and docs/.

## LAA employee chat connection and composer

The cached opening view keeps its model/effort menus and send state visible
above the keyboard. Until the target employee is connected, the menus explain
why values are unavailable. The preview can journal one send and show its pending
echo during attach. After a terminal open failure, the draft remains editable;
the user must retry the connection before queueing a new send. Retry does not
submit an unsent draft. The header is a top bar over the transcript (2026-11-13,
owner request: it took too much room): a 78 pt mascot on the row of the back and call buttons with the name
directly under it, the same size and position
in the opening preview and the live chat, and the transcript scrolls beneath
it instead of being clipped below a reserved block. Accessibility type sizes
use a 66 pt mascot. Ending Japanese composition releases the preview route,
with the draft retained for the same employee.

The Chat tab lists Monet in the same row shape and 48 pt mascot as every other
employee (2026-11-13, owner request); Monet stays first with its call button.
The row of the owner's own recent sentences above the composer, and its
Settings switch, were removed (2026-11-13, owner request).

Opening an employee chat uses the ordinary 30-second launch budget. The former
eight-second deadline cancelled an in-flight connection and left a failed
preview requiring manual retry. This budget does not extend authentication,
approval, pause or stop requirements. The regression covers failed preview,
keyboard controls, draft handoff, the eight-second boundary and final expiry.

**Siblings:** opening preview · live employee Chat and widget entry (one header) · Chat list on iPhone and Mac · reconnect and durable send recovery · group rooms and Work details (separate runtimes)

**Code**
- `Conduit/LAA/Chats/LAAEmployeeChatOpening.swift`, `Conduit/LAA/Staff/LAAEmployeeChatToolbar.swift`,
  `Conduit/Views/V2/V2ConversationScreen.swift`, `Conduit/LAA/Chats/LAAChatsContent.swift`,
  `Conduit/Views/Components/ComposerBar.swift`
- Attach and replay: `Conduit/Services/AppState+WidgetLaunch.swift`, `Conduit/Services/AppState+PendingSend.swift`, `Conduit/Services/AppState.swift`, `Conduit/Services/HermesClient.swift`, `Conduit/LAA/Chat/LAAChatEventReplay.swift`
- Tests: `ConduitTests/LAAChatConnectionTests.swift`, `ConduitTests/LAAConversationHeaderSnapshotTests.swift`, `ConduitTests/LAAEmployeeChatPreviewTests.swift`,
  `ConduitUITests/LAAChatsUITests.swift`, `ConduitUITests/LAAChatDesignUITests.swift`,
  `ConduitUITests/LAAChatComposerUITests.swift`, `ConduitUITests/LAAChatRuntimeChipUITests.swift`

**Rulings**
- The header overlays the transcript and is the same in the preview and the live chat (owner, 2026-11-13).
  At accessibility text sizes and on a Mac the live chat's header takes its own row above the transcript, so a tall header never hides the newest message (2026-11-27, laa/v2-design; owner's 2026-11-26 capture findings 5 and 12).
- Monet's row on the Chat tab is the common employee row (owner, 2026-11-13).
- No suggestion row above the composer (owner, 2026-11-13). Upstream's opt-in `PredictiveRow` is a separate
  feature and stays off by default.
- The preview's cached transcript, draft and queued send are employee- and dashboard-scoped. The pending UUID carries through the matching live attach; leaving or switching cannot deliver it to a different chat. An uncertain submission uses the durable probe instead of automatically resending. Nonessential metadata does not block employee admission; context waits for attach and can retry once after an ownership-checked resume on a definitive reaped-session reply. The live model menu offers a read retry instead of an indefinite spinner when the transport exists but chat runtime operations are unavailable.
- Preserve-current socket recovery uses the prior session, process epoch and sequence cursor. It merges contiguous replay with live frames buffered during rebind, deduplicates events and redelivers open requests. Incompatible, truncated or gapped replay falls back to durable reconciliation, not another prompt submission.
- Live reasoning text is opt-in on the current socket: only a host advertising `reasoning_delta_optin` receives `include_reasoning_deltas` on create or resume (including compact reconnect). No reasoning display preference is written. Without it, work status is still shown but no reasoning text is requested.

**Open gaps**
- Host support for opt-in reasoning and replay is a separate deployment requirement.
- The preview's first message sits about 7 pt lower than the live chat's.

**Checked:** 2026-12-06, d1842ee46 (laa/env-opt-wp4: dropped Chat Projects sibling after owner removal); 2026-12-06, laa/chat-header-lift-20261206 (fup_ec38831f0c3d: heading rises `topLift` above the control row, 14 pt iPhone / 8 pt Mac, art kept under the status bar and window edge; `LAAConversationHeaderSnapshotTests`; iOS/Catalyst Release via `laa-app-gate pre`); 2026-11-29, laa/hortensia-forcesend-integrate (moved staff Chat/Routines switch inline beside employee name pill in `LAAEmployeeChatToolbar`, lifted `LAAChatThreadState`/`LAAChatThreadHost` to `V2ConversationScreen`/`ChatView` fixing top safe-area clipping, added execution-ordered scheduled routines list with `displayName`/`?staff=` filter, and switched `#if LAA_BUILD` Chat/Work/Group busy sends to immediate interrupt+delivery removing `送信待ち`; iOS/Catalyst Release builds, `check-l10n-coverage`, `check-feature-map`, `laa-design check` and Bridge suite passed); 2026-11-28, laa/usage-ultra-claude (meters named Claude Ultra and Gemini (laalabx) on the cards and on each provider's first widget row; an unknown reading says 未取得, never 0%; `LAAUsageV2ModelTests`, `LAAUsageV2SnapshotTests`, `LAAUsageWidgetTests` updated); 2026-11-28, master (Usage column redesign: Claude and Gemini only, mark on each provider's first row, Antigravity mark for Gemini; `LAAUsageV2ModelTests`, `LAAUsageV2SnapshotTests` assertions updated, parse-checked only, not built or rendered here); 2026-11-28, laa/v2-design-residual (the opening screen's empty field reads Message, as the live composer does); 2026-11-27, laa/v2-design (header row at accessibility sizes and on a Mac, overlay otherwise: `LAAChatDesignUITests`, `LAAChatRuntimeChipUITests`); 2026-11-25, laa/v2-chat (preview send and failed-open retry, model menu, attach, reasoning opt-in and replay); 2026-11-15, laa/selection-style (header mascot 78 pt, 66 pt at accessibility sizes: header snapshots at 375/440, `LAACompactChatSnapshotTests`, `LAAChatDesignTests` on the 440×956 simulator, light and dark); 2026-11-14, laa/final-chat-visual (header mascot 66 pt, 56 pt at accessibility sizes: header snapshots at 375/440, LAACompactChatSnapshotTests, LAAChatDesignUITests on the 440×956 simulator, light and dark; Mac window shots); 2026-11-13, 3ef5680d (laa/chat-ui-layout): 42 tests on the 440×956 simulator (header snapshots at 375/440,
normal and accessibility sizes, light and dark; Chat list, conversation, preview, composer and send-scroll UI tests).

## Hermes is waiting on you

An approval, a clarify question or a phone change that Hermes can't go on
without.

Clarify tool completion settles the live card by tool-call/request identity;
`request.cancel` also carries resolved answers from another surface. An
authoritative `open_requests` snapshot retires cached native requests absent
from that list. Replayed requests cannot reopen terminal cards. No expired
answer is promoted to approval. The iPhone UI regression enters an answer,
sends its original request ID and renders the resumed response, plus timeout,
cancelled and answered-elsewhere states. Owner TestFlight acceptance is tracked
in Linear; automated fixtures contain only synthetic questions and answers.

**Siblings:** chat card · notification · Classic voice (phone, CarPlay) ·
Gemini Live · Qwen Live · Grok Live · GPT-Live · Local Live · Watch calls ·
a call from Hermes about it · a confirmation Hermes shows on the call screen · group
rooms · your agents' approvals in rooms other people host · the resume jump ·
what models and Settings say about it

| Where | Says it | Answer by voice | Card on screen |
|---|---|---|---|
| Classic | approvals, and questions with their numbered choices | approvals and phone changes, yes or no; a question's answer, by number, label or own words | over the voice sheet (approval or question card); not on CarPlay |
| Gemini, Qwen, Grok, GPT-Live | a job's approval or question, with its choices | job approvals, once or deny; job questions by number or own words | above the job strip: the call's chat card, else the job's Run and Reject or choices |
| Local Live | approvals and questions, with choices | yes or no; a question's answer | as Gemini (one call screen) |
| Watch | job approvals; a call from Hermes' question or approval | Gemini, Qwen, Grok and Local Live answer the call's question, and its approval when "Approve from the Watch" is "Tap or voice"; GPT-Live answers questions only | Approve once and Deny |
| Group rooms | no voice | no voice | Run and Reject above the composer |

A call Hermes made about an approval or question is briefed from the
chat's card: every question with its numbered choices (marked
"(Recommended)" as Hermes wrote them), the command and why, and what Hermes
wrote before asking. The user answers by voice: `answer_approval` and
`answer_question` on Gemini, Qwen, Grok and Local Live agent mode, "Approve:",
"Deny:" and "Answer:" on GPT-Live. A number or "the recommended one" sends
what that choice's tap sends. Hermes is paused while it waits, so asking it
to explain goes as the answer itself, starting "Before I choose:". On the
Watch the iPhone reads the plugin's copy (`GET /calls/waiting`) and the
answer goes to the host through the grant's `answer_call`, bound to the
call's chat (plugin 0.70.0, capability hermes-call-answers). On Local Live
the host answers with the user's words (`_local_live_call_answer`).

Several questions with at least one to type in are a form (`isForm`): the
chat card shows a field for each, a text box or a menu of its choices
(with Something else… and Leave blank), and one Send. A field left blank
goes back empty, which Hermes reads as skipped, and shows Skipped, in
history too. A single question, or choices only, keeps the card that
answers each one. Voice asks a form one question at a time, saying it may
be left blank, and "skip" in the app's languages leaves it so
(`HermesCallWaiting.isSkip`; the plugin's `is_skip` for the Watch); a job's
card on the call screen has Leave blank. Through the relay a blank goes
empty when sealed or to relay 0.18 (capability clarify-skip), else as
"(left blank)". Conduit's chat note asks Hermes for a form when it needs
several details only the user can give (notifier 0.82).

**Code**
- Chat card: `Conduit/Views/ChatView.swift` (ApprovalCard, ClarifyCard, ClarifyQuestionRow's form field), `Conduit/Services/ApprovalDisplayText.swift`, `Conduit/Services/AppState.swift` (respondToApproval, legacyApprovalTarget, respondToClarifyForm)
- Forms and blank answers: `Conduit/Models/Models.swift` (ClarifyActivity.isForm, ClarifyQuestion.formAnswer, isSkipped), `Conduit/Models/ClarifyHistoryRecord.swift`, `Conduit/Services/HermesClient.swift` (pendingClarifyActivity), `Conduit/Services/PushNotificationService.swift` (blankAnswer)
- What waits, and spoken picks: `Conduit/Voice/HermesCallWaiting.swift` (block, answerRule, pickedChoices, spokenQuestion, isSkip)
- Classic and Local Live: `Conduit/Services/AppState+SpokenApprovals.swift` (answerQuestionBySpeech, noteClarifyForClassicVoice, openChatWaitingCards), `Conduit/Voice/SpokenApprovals.swift`, `Conduit/Voice/VoiceConversationController.swift` (noteApprovalWaiting), `Conduit/Views/VoiceConversationSheet.swift` (VoiceApprovalPanel), `Conduit/Voice/LocalLive/LocalLiveTurnRunner.swift` (approvalLine, waitingQuestion)
- Live modes: `Conduit/Voice/VoiceBackgroundJobs.swift` (waitingNotice, answerJobApproval, answerJobQuestion), `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift`, `Conduit/Voice/GPTLive/GPTLiveConversationController.swift` (jobApprovalRule), `Conduit/Views/LiveVoiceCallJobs.swift` (LiveVoiceWaitingPanel), `Conduit/Views/LiveVoiceCallSheet.swift`
- Call from Hermes: `Conduit/Voice/HermesCalls.swift` (instructionBlock), `Conduit/Services/AppState+HermesCalls.swift` (liveHermesCallInstructions, noteHermesCallChatWaiting, answerHermesCallApproval, answerHermesCallQuestion, watchHermesCallWaiting)
- Phone changes: `Conduit/Phone/PhoneChangeConfirmation.swift`, `Conduit/Phone/PhoneVoiceTools.swift` (confirmsChange)
- Call-screen confirmations: `Conduit/Services/PresentedScreens.swift` (PresentedConfirm.isConfirmed), `Conduit/Voice/VoiceBackgroundJobs.swift` (VoiceThreadRouting.containsRefusal), tests in `ConduitTests/PresentedScreensTests.swift`
- Watch: `ConduitWatch/WatchCallView.swift` (WatchApprovalCard), `ConduitWatch/WatchDirectCallModel.swift` (answerCallThroughRelay, answerApprovalByVoice, answer: said as a text update when the call reconnects), `ConduitWatch/WatchBridgeCallModel.swift` (answerCall), `Shared/WatchVoice/WatchCallAnswer.swift`, `Shared/WatchVoice/WatchJobRelay.swift`, `Conduit/Watch/WatchDirectBroker.swift` (grants), `Conduit/Watch/WatchToolGrantClient.swift` (answer_sessions, answer_approvals), `Conduit/Watch/WatchSettingsSection.swift`
- Group rooms: `Conduit/Views/GroupChatView.swift` (GroupApprovalCard)
- Resume jump: `Conduit/Services/ChatResumeCoordinator.swift` (pendingClarifyMessageID, PendingDecisionKind), `Conduit/Views/ChatView.swift` ("Go to your question", "Go to the approval", "Go to the request" for an input card)
- Settings text: `Conduit/Views/GeminiLiveViews.swift`
- Rooms other people host: `notifier/room_approvals.py` (your agents' approvals there, the session their notification names, the answer through this Hermes' API server), `notifier/dashboard/plugin_api.py` (/rooms/approvals, /rooms/approvals/answer, capability room-approvals), `notifier/cli.py` (rooms approvals, approve, deny)
- Notifier: `notifier/events.py` (the push), `notifier/clarify_loop.py` (a call's answer wins), `notifier/calls_store.py` (the waiting copy, map_answer, is_skip, may_leave_blank), `notifier/calls.py` (follow_approval), `notifier/__init__.py` (the approval hook), `notifier/dashboard/plugin_api.py` (/calls/waiting, answer_call, _local_live_call_answer), `notifier/phone_tool.py` (the wording models read), `notifier/turn_surface.py` (FORM_HINT), `notifier/relay/src/server.mjs` (a batch question's blank answer)
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (the Watch broker's grant answers keep Conduit running through it)

**Rulings**
- A spoken answer counts only when exactly one item is waiting, and for an approval it can only approve once or deny; a question takes a choice or the user's own words (2026-10-20, #991; questions answered by voice too, Eric 2026-10-24, #1194).
- A phone change needs the user's own yes, as their next words after the reply that asked (2026-10-20, #991, #1051).
- Only the user's own words answer: never the model's judgment, a web page or a job's output (2026-10-20, #991).
- What a refusal is, the handset decides: on a call-screen confirmation, a no, cancel, wait or refuse verb in the user's words, in any shipped language, vetoes whatever Hermes listed in spoken_yes. Classic approvals and phone changes take only the handset's own yes, so no Hermes-listed phrase reaches them (2026-10-24, #1042, #1191).
- A spoken pick that points at one choice ("two", "the recommended one", its label) sends what its tap sends; anything else goes to Hermes as the user's words (2026-10-24, #1194).
- Asking Hermes to explain while it waits is the answer itself, starting "Before I choose:" (for an approval, a deny's reason, only on the Watch's Local Live, whose host denies with the user's words; the other approval answers carry no reason), since its turn is paused on the prompt (2026-10-24, #1194).
- On the Watch, an approval is answered by voice only with "Approve from the Watch" on "Tap or voice" (the grant's `answer_approvals`), and never by GPT-Live; `answer_call` answers only the call's own chat (2026-10-24, #1194, notifier #343).
- A call from Hermes rings a Watch on Local Live too: the speech server says why Hermes called, the host takes the user's words as the answer, and what they say after goes to the Watch call's own chat (Eric 2026-10-24, replacing the iPhone-only rule; #1194, notifier #343).
- CarPlay shows no card: Apple allows only the voice control template while voice runs, so the ask is spoken and the listening window takes the answer (2026-10-24, #1194).
- Classic's notice tells the user to hold to talk under push to talk, and to answer on the card while the microphone is paused (2026-10-24, #1194).
- The resume jump and its button go to the newest question, approval or input card (a password, login or code) waiting on the user (2026-10-24, #1194; input cards 2026-10-26, #1301).
- A voice mode says an approval went only once Hermes took it: the phone's modes read the gateway's `resolved` count (expired otherwise), and the Watch's `answer_call` and Local Live wait up to 10 seconds for the plugin's follower to settle it, saying it didn't go through when no pending request was the one read out, and taking back an answer nothing picked up (2026-10-24, notifier 0.70.1).
- Most questions stay multiple choice: only several questions with one to type in make a form. A form sends once something in it is filled in, and its blank fields go to Hermes as skipped (Eric 2026-10-26, #1294, notifier #391).
- An approval one of your agents' turns waits for in a room someone else hosts is answered only on your own Hermes, once or deny, never by the room's host. Its notification goes out as for any chat, named by the agent's hidden chat for the room, which the chat card's `approval.respond` can't reach (4001 on Hermes c73cbcc4), so the plugin's list names that `session_key` and the answer goes through POST /rooms/approvals/answer. A call from Hermes about one answers it as about any other approval, since `calls.follow_approval` answers Hermes' own queue by that key (2026-10-27, notifier #416).
- "Skip" leaves only a form's question blank. Only a choice the words name whole ("Pass") is picked instead, not one inside them ("leave it blank" beside a choice called Blank), and a question or a negation ("don't skip it") is an answer; the phone and the plugin read it the same way (2026-10-26, #1294, notifier #391).

**Open gaps**
- Group rooms: the card's failure line shows the error text raw, while the chat card reveals hidden characters in its error and expiry text (#951 follow-up).
- Your agents' approvals in rooms other people host have no card in the app yet, and their notification opens a hidden chat the app doesn't show, whose card couldn't answer them. C3 (on `linked-rooms`) adds the card, matched to the notification by its `session_key`; until then `hermes conduit-push rooms approvals`, `approve` and `deny` answer them, as does a call from Hermes about one.

**Checked:** 2026-10-27, #1351 (your agents' approvals in rooms other people host, notifier #416); 2026-10-26, #1301 (the jump button goes to input cards too); 2026-10-26, #1294 (clarify forms: a field for each question and one Send, blanks skipped on every transport, "skip" by voice; notifier #391); 2026-10-26, #1247 (the Watch broker's grant answers keep Conduit running through BackgroundTaskHold); 2026-10-25, Qwen in the siblings, the table and the Watch row, at #1182, carried in #1235; 2026-10-24, at #1221, for a Watch call's answer or voice approval whose reply lands while the call reconnects (said as a text update, not dropped); at #1207 (notifier 0.70.1), for the Watch's "approved" when nothing ran; at #1194 (after #1188, the approval card's shield); at #1191: message.interim ends a Local Live reply's approval wait and a voice job's needs-input state, as other output does (#912 review); the chat card's #951/#952 follow-ups; the call-screen confirmation's refusal veto (#1042).

## Passwords, logins and codes Hermes asks for

A value only the user may give, typed on a card and sent straight to the
tool that asked, never into the chat or to the model: a sudo password, a
secret, a password manager's master password, a website's login (Hermes is
on its sign-in page and has none saved) or a website's one-time code.
Hermes asks with a server request (`sudo`, `secret`, `vault.unlock_prompt`,
`vault.save_login`, `vault.code`), answered `{value}`; an empty value skips.

**Siblings:** chat card (chats, project chats, Bot Chat) · reopening the
chat (a resume's `open_requests`) and Hermes withdrawing it
(`request.cancel`) · the jump button · Classic voice's screen and the call
screen · the minimised call bar · voice modes saying Hermes waits ·
a voice job's card · CarPlay · Watch calls · a call from Hermes · Hermes
Desktop's dialogs (upstream, the reference) · notification · group rooms ·
Text (not needed: no README, docs, Settings or model-facing text describes
these prompts)

**Code**
- Requests: `Conduit/Services/HermesClient.swift` (handleServerRequest, respondToInputPrompt), `Conduit/Services/StreamEventParser.swift` (request.cancel), `Conduit/Models/Models.swift` (InputPromptActivity: from, loginAnswer, codeAnswer)
- Reopening: `Conduit/Models/Models.swift` (InputPromptActivity.pending(inOpenRequests:)), `Conduit/Services/HermesClient.swift` (resumeSessionObject, which refuses a replayed request no card can show)
- Card: `Conduit/Views/ChatView.swift` (InputPromptCard), `Conduit/Services/AppState.swift` (applyInputPromptActivity, expireInputPrompt, respondToInputPrompt)
- Jump button: `Conduit/Services/ChatResumeCoordinator.swift` (pendingClarifyMessageID, PendingDecisionKind), `Conduit/Views/ChatView.swift` (ChatJumpControls)
- Voice screens: `Conduit/Services/AppState+SpokenApprovals.swift` (openChatWaitingCards, openChatWaitingInputs), `Conduit/Views/VoiceConversationSheet.swift` (VoiceApprovalPanel), `Conduit/Views/LiveVoiceCallJobs.swift` (LiveVoiceWaitingPanel)
- Voice lines: `Conduit/Voice/LocalLive/LocalLiveTurnRunner.swift` (needsInputLine), `Conduit/Voice/VoiceBackgroundJobs.swift` (waitingNotice)
- Tests: `ConduitTests/HermesClientTests.swift`, `ConduitTests/ClarifyBatchStateTests.swift`, `ConduitTests/ChatResumeCoordinatorTests.swift`

**Rulings**
- What the user types lives only in the card's view state and goes once onto the socket: never on the message, in a cache, a log or a notification. The card is live-only; reopening the chat brings it back from `open_requests`. A card shown before a profile switch never sends: it expires (2026-10-26, #259, #1301).
- Never asked or answered by voice: Local Live and a voice job's notice say Hermes waits and where, the other live modes only show the card on the call screen, and Classic voice shows it too, but no listening window opens for it and nothing asks for the value aloud. A live call's open microphone and Classic's barge-in still hear the room, so a user who reads a code out loud is heard like any other speech (2026-10-26, #1301).
- A website login names the exact origin it is saved for, its title the origin's own host, or the origin itself when it has none (never a separately sent site name), and goes as JSON `{identifier, password}`, the identifier trimmed and the password as typed (spaces alone are no password, as on the other cards); a code drops the spaces and dashes a site groups it with. As in Hermes Desktop: the code is shown as typed, Don't save and Skip answer empty, and the code request's `hint` is not shown (Hermes always sends it empty) (2026-10-26, #1299, #1301).
- No password or username autofill type on the login card: iOS would offer to save the site's login under Conduit's own domain. The code field offers a code from a text message or email (2026-10-26, #1301).

**Open gaps**
- Notification: none for any of these. Hermes gives plugins no hook on server requests, and `browser_vault` can't tell before it runs whether it will ask (a saved authenticator key fills codes itself).
- Group rooms show no card for these.
- Classic voice says nothing when one arrives, so on CarPlay, which shows no card, the conversation sits on thinking until it is answered on the phone. Its spoken notices open a listening window for the answer, which these must not have; a notice without one is still to build.
- A voice job waiting on one shows no card on the call screen or Classic voice's screen: the job keeps only that it needs input, so the call says to open it in Conduit (waitingNotice). The same goes for Watch calls, which have no card at all.
- The minimised call bar shows no card, as for approvals and questions; opening the call shows it. A call from Hermes is never about one: the plugin calls only for approvals and questions.

**Checked:** 2026-10-26, #1301 (website logins and codes, #1299).

## Voice follow-ups

What the user adds or changes by voice while Hermes is already working on
their request.

**Siblings:** Gemini Live · Qwen Live · Grok Live · GPT-Live · Local Live · Classic
(phone, CarPlay) · Watch calls · the composer's Steer, Interrupt and Queue ·
the outcome text each model is told

| Where | Add to the work | Change or stop it |
|---|---|---|
| Gemini, Qwen, Grok, Local Live agent | `interrupt_job` with kind add: `session.steer` | kind change, or none: `session.redirect` |
| GPT-Live | "Add to job N:": steer | "Job N:": redirect |
| Local Live, Hermes turns | none | a correction redirects the running reply; past two corrections in one model step, or while the chat runs a turn that isn't the call's, the words wait as the chat's next spoken turn (Queue) and the call follows that turn |
| Classic | speech while Hermes thinks, or over its acknowledgement, steers it | talking over the reply starts a new turn |
| Watch | the relay's `interrupt_job` carries the kind; GPT-Live reads "Add to job N:" | as on the phone |

**Code**
- Gemini, Grok and Local Live agent: `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift` (interrupt_job)
- GPT-Live: `Conduit/Voice/GPTLive/GPTLiveDelegationBridge.swift` ("Job N:", "Add to job N:")
- Local Live, Hermes turns: `Conduit/Voice/LocalLive/LocalLiveTurnRunner.swift` (correctionsPerStep, wait, settleWaiting, awaitFollowUp, isSilenceMarker, hermesNotice, couldBeNoticePrefix, stoppedLine, VoiceThreadBusyError queue wait), `Conduit/Services/AppState.swift` (queueLiveVoiceTurn)
- Classic: `Conduit/Services/AppState.swift` (steerForVoice), `Conduit/Voice/VoiceConversationController.swift` (isSteerAvailable), `Conduit/Voice/VoiceSpeechDetector.swift`
- Jobs: `Conduit/Voice/VoiceBackgroundJobs.swift` (followUp, VoiceFollowUpOutcome)
- Steer and redirect calls: `Conduit/Services/HermesClient.swift`
- Composer: `Conduit/Views/Components/ComposerBar.swift`
- Watch: `Shared/WatchVoice/WatchJobRelay.swift`, `Shared/WatchVoice/WatchBridgeDelegation.swift`, `ConduitWatch/WatchBridgeCallModel.swift`
- Notifier (Watch relay jobs run on the host): `notifier/dashboard/plugin_api.py`

**Rulings**
- The voice model judges what the user meant, Conduit enforces and routes it, and Hermes reads the user's own words (2026-10-08, #451).
- "Add" goes as `session.steer`; "change", hold and cancel go as `session.redirect`. No kind, or a refused steer, falls back to redirect. The same in every live mode (2026-10-21, #1157).
- An unattached call with one running job and no job number follows up into that job; "New job:" starts another (2026-10-09, #472). Once the call has taken its first request's chat, a follow-up goes into that request while it runs, and "New job:" is the chat's next turn (Eric, 2026-10-25, #1252).
- Steering in the chat never waits for an OK (2026-10-08, #451).
- Local Live, Hermes turns (LAA, 2026-12-09, req_6fac9cf7a12e): Hermes restarts a reply's model step for each correction and fails the turn past three restarts since the model last answered, then runs the unapplied words as a turn without the voice route. So a step takes two corrections at most; the next words go as a queued spoken turn (`voice_turn`, so they keep the call's model), and the call follows that turn, saying the running reply meanwhile. Words spoken while the chat runs a turn that isn't the call's are never steered into it: they wait the same way, the call says so once, and only the turn that answers them is said. A reply that fails after a correction gets a short grace for the turn Hermes runs for the words it couldn't fit. A reply that is only a silence marker (NO_REPLY, [SILENT]) is never said.

**Open gaps**
- After a steer the model is still told Hermes "changes course now": steer and redirect both end as `.interrupted`, and the text has four copies, in `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift`, `Conduit/Voice/GPTLive/GPTLiveDelegationBridge.swift`, `Shared/WatchVoice/WatchJobRelay.swift` and `Shared/WatchVoice/WatchBridgeDelegation.swift` (#1157).

**Checked:** 2026-12-09, laa/call-continuity-20261209 (Local Live, Hermes turns: corrections per step, queued spoken turns behind the call's reply or another turn, failed-correction grace, silence markers; `VoiceConversationControllerTests` Local Live turn tests); 2026-10-27, #1390 (Classic: speech over Hermes' acknowledgement steers); 2026-10-25, at #1252, for a call that took its first request's chat; Qwen in the siblings and the table, at #1182, carried in #1235; 2026-10-23, seeded from main at 64d53c3.

## Job results during calls

How a background job's result, failure or question reaches the user while a
call is still going, and what of it stays after.

**Siblings:** Classic · Gemini Live · Qwen Live · Grok Live · GPT-Live · Local Live (agent
mode, Hermes turns) · Watch calls · CarPlay · the call screen's job cards ·
the saved transcript's job cards · `docs/VOICE_BACKGROUND_JOBS.md`

| Where | How a result arrives |
|---|---|
| Classic | Hermes summarizes it in the call's own session; failures and questions are short spoken notices |
| Gemini | on the job's own tool call once the model is quiet; sent again as text after 6 s of silence |
| Grok | a text turn, sent only while quiet; sent once more if the model says nothing for 6 s |
| GPT-Live | on the delegation, after the user has finished talking; sent once more if the model says nothing for 6 s |
| Local Live agent | an update, as in Grok, checked the same way |
| Local Live, Hermes turns | dropped: Hermes' reply is already the call's turn |
| Watch | the relay's job news, at the next quiet moment; sent once more if the model says nothing for 6 s |

**Code**
- All modes: `Conduit/Voice/VoiceBackgroundJobs.swift` (takeNotice, outcomePrompt, showOnScreen, VoiceJobCallAnchor)
- Gemini and Grok: `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift`, `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift`
- GPT-Live: `Conduit/Voice/GPTLive/GPTLiveConversationController.swift` (userQuietInterval, confirmResultSaid), `Conduit/Voice/GPTLive/GPTLiveDelegationBridge.swift`
- Local Live: `Conduit/Voice/LocalLive/LocalLiveNoticeRoute.swift`
- Classic: `Conduit/Voice/VoiceConversationController.swift`
- Call screen: `Conduit/Views/LiveVoiceCallJobs.swift` (LiveVoiceJobCard, LiveVoiceCallTimeline), `Conduit/Services/AppState+PresentedScreens.swift` (cards Hermes shows)
- Saved transcript: `Conduit/Services/AppState.swift` (voiceJobStartedNote), `Conduit/Voice/VoiceJobLinkNote.swift`, `Conduit/Views/VoiceJobLinkCard.swift`
- Job lists (list_jobs, Classic's status, GPT-Live's status note): `Conduit/Voice/VoiceBackgroundJobs.swift` (listedJobs), `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift` (listResult); the Watch's: `Shared/WatchVoice/WatchJobRelay.swift` (listing), `ConduitWatch/WatchDirectCallModel.swift` (apply, for the iPhone's answer), `Conduit/Watch/WatchDirectBroker.swift` (listedJobs; result, for the jobs the iPhone runs), `Shared/WatchVoice/WatchVoiceWire.swift` (DirectToolResult.newsJobs), `notifier/dashboard/plugin_api.py` (_WatchJobs.list)
- Watch: `Shared/WatchVoice/WatchJobRelay.swift` (notice), `ConduitWatch/WatchDirectCallModel.swift` (checkNewsSpoken, answer, lostAnswerText), `ConduitWatch/WatchBridgeCallModel.swift` (checkNewsSpoken), `Conduit/Watch/WatchDirectBroker.swift` (lateAnswers, jobRefusal)
- Notifier (Watch relay jobs): `notifier/dashboard/plugin_api.py`
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (the Watch broker's tool and poll answers)

**Rulings**
- A result never talks over the user: it waits for a quiet moment, and the model answers what the user just said first (2026-10-04, #381).
- Results show during the call as job cards on the call screen, on the phone only, with no writes to the host mid-call (2026-10-03, #364).
- The saved transcript links each job the call started, drawn as a card (2026-10-03, #358; 2026-10-18, #758).
- Local Live agent calls announce results; calls that hand each turn to Hermes drop them (2026-10-23, #1160).
- A result that can't go out now is kept, never dropped: GPT-Live's quiet replies wait with the spoken ones, and replies still on their way when a conversation ends or is replaced go back to pending, as Gemini's unsent answers become text updates (2026-10-24, #1223).
- On the Watch, a job answered as accepted that Hermes then refuses is taken back as news, and an answer that can't go on its call while the session reconnects is said as a text update, as the phone's fallback is (2026-10-24, #1221).
- The request whose chat an unattached call took is the call's, not a job of it: its line in the saved transcript is "Asked the chat", a settled job no longer owns its chat's events (the call's later turns and typed turns there are theirs), and at hang-up it is let go of like the call's chat turns, never announced or listed to a later call. Its result is told as a chat reply; a failure keeps the job's failure notice, since its reason is a raw start or Hermes error, not a line to speak. While it runs it counts as one of the chat's three requests in flight and, being real work on Hermes, one of the call's three running jobs, and it stays on the call's job list and its job card, so the model can still correct or cancel it, "cancel all" included (2026-10-25, #1252).

**Open gaps**
- GPT-Live's model can't put a card on the call screen: Gemini, Grok and Local Live agent have `show_on_screen`, GPT-Live has no marker for it. Cards Hermes shows still appear (#366).

**Checked:** 2026-10-28, #1407 (a line ending in a file-path link isn't read as a saved call's job note); 2026-10-26, #1247 (the Watch broker's tool and poll answers keep Conduit running through BackgroundTaskHold); 2026-10-25, at #1252, for the request whose chat an unattached call took; Qwen in the siblings, at #1182, carried in #1235; at #1224: a result counts as told once the model says something after it or once it has gone out twice (one resend, GPT-Live and Watch included), and a job stays on the job lists until then (#1210), a direct Watch call's iPhone-run jobs included; one already sent when the call ends counts as told, never carried into the next call. Earlier at #1223, for GPT-Live's replies that couldn't go out; at #1221, for the Watch's late refusals and answers lost to a reconnect; at 78f21da; at #1191; at #1220: a cut screen card reads fences as "Code fences in messages" says.

## Tools and consent in calls

What a call can do for the user (phone features, health and location reads,
finding chats, web lookups) and the consent each needs.

**Siblings:** Gemini Live · Qwen Live · Grok Live · GPT-Live · Local Live agent · Classic
(Hermes' own tools) · Watch calls · CarPlay · the phone features set · the
consent screens · the tool text each model reads, in Conduit and the notifier

**Code**
- Phone tools: `Conduit/Phone/PhoneVoiceTools.swift`, `Conduit/Phone/PhoneChangeConfirmation.swift`
- Host reads for live modes: `Conduit/Voice/VoiceHostTools.swift` (VoiceHostTool, gptLiveRules), `Conduit/Services/AppState+VoiceHostTools.swift`
- Declarations: `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift` (declarations, watchDeclarations); GPT-Live markers: `Conduit/Voice/GPTLive/GPTLiveDelegationBridge.swift`
- Chats by voice: `Conduit/Voice/VoiceChatFinder.swift`, `Shared/WatchVoice/VoiceChatToolText.swift`
- Asking-first instructions (runtime and Settings preview): `Conduit/Voice/LiveVoiceStyle.swift`; brand and rule tests: `ConduitTests/LAABuildBrandTests.swift`, `ConduitTests/GeminiLiveVoiceTests.swift`
- Provider consent: `Conduit/Voice/LiveVoiceProviderConsent.swift`, `Conduit/Services/AppState+LiveVoiceConsent.swift`, `Conduit/Views/LiveVoiceConsentViews.swift`
- Consent for reads, per mode: `Conduit/Views/HealthSettingsViews.swift`, `Conduit/Views/LocationSettingsViews.swift`, `Conduit/Views/PhoneSettingsViews.swift`
- Watch: `Conduit/Watch/WatchDirectBroker.swift` (directToken: consent checked again once the token is minted), `Conduit/Watch/WatchToolGrantClient.swift`, `Shared/WatchVoice/WatchToolRelay.swift`
- Notifier: `notifier/phone_tool.py`, `notifier/health_tool.py`, `notifier/location_tool.py`, `notifier/maps_tool.py`, `notifier/conduit_first.py`, `notifier/dashboard/plugin_api.py` (/voice-tools), `notifier/relay/src/watch-tools.mjs`
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (the Watch broker's directToken and tool answers)

**Rulings**
- Live calls do phone actions on the device rather than handing them to Hermes (2026-10-20, #991).
- Live modes read health, location and calendar through the host's /voice-tools, with consent for each voice mode that names its provider, off by default (2026-10-14, #585, notifier #104).
- A live provider hears nothing until the user agrees, once per provider on the device; Local Live never asks (2026-10-20, #1052). Qwen asks for Alibaba Cloud on its own, and a Watch token minted while the user took consent back is dropped, not sent (2026-10-25, #1182).
- Conduit's tools come first: models use them before handing work to Hermes or older routes such as gog (2026-10-16, #634, notifier #121).
- With asking first on, a held request goes to Hermes only on the user's own yes, read the same way in every live mode: Gemini, Grok and Local Live's send_request and GPT-Live's next delegation. A no drops it, other words change it or keep it waiting (2026-10-24, #1223).

**Open gaps**
- The consent ask doesn't cover Classic with cloud speech through the host, or Local Live (#1052).
- A Watch Gemini call can't be ended from the phone when consent is taken back (#1052).
- Watch GPT-Live and Local Live calls have no phone tools, and the Watch doesn't announce Hermes' phone changes (#994).
- Classic finds and reads old chats through Hermes' session_search but can't open one in Conduit (#535).

**Checked:** 2026-11-24, BUS-504 (the single asking-first rule uses the LAA name in live prompts and Settings; no consent, tool, or default-build changes); 2026-10-26, #1305 (VoiceChatFinder's search leaves Kanban workers out; see Kanban workers' transcripts); 2026-10-26, #1247 (the Watch broker's token and tool answers keep Conduit running through BackgroundTaskHold); 2026-10-25, Qwen in the siblings, and a Watch token minted after consent was withdrawn, at #1182, carried in #1235; 2026-10-24, at #1223, for send_request's yes; 2026-10-23, seeded from main at 64d53c3; at #1191, Location's rule delete says when no dashboard is open (#972 review), which changes nothing about consent.

## Acknowledging work handed to Hermes

What a live model says when it hands a request to Hermes, so the user knows
it heard without hearing the same line every time; also Classic's delivery
of Hermes' own acknowledgements while its turn runs.

**Siblings:** Gemini Live · Qwen Live · Grok Live · GPT-Live · Local Live agent ·
Watch calls · CarPlay · calls from Hermes · the web lookup heads-up · the
instructions preview in Voice settings · Classic (Hermes speaks for itself:
its `message.interim` notes are said as they arrive) · Local Live, Hermes turns (not needed: Hermes' reply is the
turn) · the notifier (no acknowledgement text there; it already sends `message.interim`) · Settings captions and
README (none: nothing describes the wording) · docs/VOICE_SETTINGS.md (Classic's acknowledgement and cutting it short)

**Code**
- The shared rule: `Shared/GeminiLive/LiveVoiceAcknowledgement.swift`; Grok and Local Live's job-claim rule (no acknowledgement text): `Shared/GrokLive/GrokLiveProtocol.swift` (jobClaimInstructions)
- Gemini, Qwen and the Watch: `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift` (instructions, acknowledgementPrompt for a quiet start_job); Grok and Local Live build the same instructions with acknowledgesOnceStarted
- The Voice settings preview shows the instructions as sent: `Conduit/Services/AppState.swift` (liveVoiceInstructionsPreview)
- Where each call builds them, phone, CarPlay and Watch: `Conduit/Services/AppState.swift` (localLiveAgentSetup, prepareWatchDirectCall, prepareWatchGrokCall)
- GPT-Live, phone and Watch: `Conduit/Voice/GPTLive/GPTLiveConversationController.swift` (briefingRules; claimsToSendToHermes, which takes an acknowledgement-only turn with no delegation as a send)
- Local Live agent: `Shared/LocalLive/LocalLiveProtocol.swift` (agentInstructions)
- Conduit's own tools need none: `Conduit/Voice/VoiceHostTools.swift`
- Web lookups: `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift` (lookupAnswerNote)
- Classic, phone and CarPlay: `Conduit/Services/AppState.swift` (notifyVoiceAssistant), `Conduit/Voice/VoiceTypes.swift` (VoiceAssistantEvent), `Conduit/Voice/VoiceConversationController.swift` (receiveAssistantEvent, drainSpeechQueue, isAcknowledgementSteerable); tests in `ConduitTests/AppStateReasoningStreamTests.swift` and `ConduitTests/VoiceConversationControllerTests.swift`

**Rulings**
- Each handoff gets a word or a few, in the model's own words and different each time; Hermes is named at most once on a call, or when the user asks who's doing it; telling the user what it's about to do counts as the acknowledgement (2026-10-25, #1251).
- Gemini and Qwen (phone and Watch) say it before start_job; Grok and Local Live (phone and Watch) only once start_job returns started; GPT-Live before the delegation (2026-10-25, #1251).
- GPT-Live's send-claim fallback counts a turn that is only an acknowledgement ("On it.", "One moment, checking.") as well as one naming Hermes, so fewer mentions don't let an undelegated request drop; "Sure." or "Okay." alone never counts. A bare "On it." with no delegation is taken as a send on purpose: the model only says it for work (2026-10-25, #1251).
- A web lookup's heads-up is said once, varied, and the answer opens without it (2026-10-05, #404).
- Conduit's own tools answer fast and need no acknowledgement (on main by 2026-10-22, b41f56c).
- Classic says Hermes' own acknowledgement (`message.interim`) as it arrives, then goes back to thinking: it is not the end of the turn and opens no listening window. Commentary already streamed is said once, and a final reply that only repeats the acknowledgement isn't said again. Cutting the acknowledgement short (talking over it, Interrupt, CarPlay's Stop, a push to talk press) steers the turn instead of cancelling it (Eric 2026-10-27, from #1384, carried in #1390).

**Open gaps**
- GPT-Live's send-claim fallback reads English phrases only: an acknowledgement in other words or another language, with no delegation, can still go unsent until the user asks again; and a short reply made only of acknowledgement words ("Let me look.") counts as a send even when the model meant to answer itself (#1251).

**Checked:** 2026-10-27, #1390 (Classic says Hermes' acknowledgements, carried from #1384); 2026-10-25, at #1251.

## Starting a call

Every way a call starts, and which chat it joins.

**Siblings:** the chat's voice button (chats, project chats, Bot Chat) · the
top bar's call button · Home's main button (its own entry, Voice beside the tabs) · the sidebar's New voice call ·
Siri, Shortcuts and the Action button · the wake phrase · widgets · CarPlay ·
the Apple Watch · Resume Call · group rooms · a call from Hermes (its own
entry)

**Code**
- Start paths: `Conduit/Voice/VoiceTypes.swift` (PendingVoiceIntent.Source), `Conduit/Services/AppState.swift` (prepareVoiceConversation, voiceWaitsForRunningTurn)
- Which chat: `Conduit/Services/AppState.swift` (liveVoiceThreadForOpenChat, savedCallToResume, keepVoiceCallWithAdoptedChat); an unattached call's first request's chat: `Conduit/Voice/VoiceBackgroundJobs.swift` (adoptCallChat, callChatJobRuns, callChatClaim, waitForCallChatClaim), `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift` (startBackgroundJob), `Conduit/Voice/GPTLive/GPTLiveDelegationBridge.swift` (send), `Shared/WatchVoice/VoiceJobRouting.swift` (wantsJobOfItsOwn); on the Watch: `Shared/WatchVoice/WatchJobRelay.swift` (joinsCall), `ConduitWatch/WatchBridgeCallModel.swift` (startArguments), `ConduitWatch/WatchDirectCallModel.swift` (joins_call), `Conduit/Watch/WatchDirectBroker.swift` (WatchCallJobSupervisor.callChat, startingCallChat, callIsLive), `Conduit/Voice/VoiceBackgroundJobs.swift` (markOpensCallChat), `Conduit/Voice/VoiceBackgroundJobs.swift` (continueJob), `notifier/dashboard/plugin_api.py` (_WatchJobs._continue_session)
- Chat voice button: `Conduit/Views/V2/V2VoiceButton.swift`, `Conduit/Views/V2/ChatVoiceButtonAction.swift`, `Conduit/Services/AppState+VoiceMessage.swift`, `Conduit/Voice/VoiceMessageRecorder.swift`
- Siri and Shortcuts: `Conduit/Intents/StartVoiceConversationIntent.swift`; wake phrase: `Conduit/Voice/Wake/WakeLifecycleCoordinator.swift`
- CarPlay: `Conduit/CarPlay/CarPlayVoiceCoordinator.swift` (CarPlayVoiceMode current and listed, conversationStartingOnPhone, prepareWaitingForConnection, establishLiveVoice, performOpenChat, openChatOnPhone, selectVoiceMode), `Conduit/CarPlay/CarPlayBrowseTemplates.swift` (CarPlayVoiceMode.all, choice), `Conduit/Services/AppState.swift` (start…ForCarPlay, releaseCarPlay… per live mode)
- A start's late answers: `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift` (callEpoch, isStarting; Gemini, Qwen, Grok, Local Live), `Conduit/Voice/GPTLive/GPTLiveConversationController.swift` (startAttempt), `Conduit/Voice/VoiceConversationController.swift` (operationGeneration), `ConduitWatch/WatchDirectCallModel.swift` (callID)
- Watch: `ConduitWatch/WatchHomeView.swift`, `ConduitWatch/TalkToHermesIntent.swift`
- A chat open elsewhere: its own entry (Chat open elsewhere)
- How an attached call behaves: `docs/VOICE_BACKGROUND_JOBS.md`
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (the Watch broker's start answers, direct, bridge, Grok and Local Live)

**Rulings**
- A live call started from a chat joins that chat for the whole call, and its requests become the chat's turns (2026-10-02, #312). An empty chat counts as a chat (2026-10-16, #679).
- Started anywhere else, a live call stands alone until its first ordinary request: once Hermes takes that job, its chat becomes the call's, as if the call had started there. Background, quick and other-profile work still runs apart, and a first request of that kind leaves the call unattached. A request said while that chat is still being made joins it, on the iPhone and in a Watch call the iPhone runs jobs for; one that finishes starting after the hang-up attaches nothing and is let go of like the call's other requests, and the next call makes its own (Eric, 2026-10-25, #1252, for #1250; replaces #312's "stands alone"; the races from #1253's tests).
- A Watch call does the same with its jobs: each later ordinary one is still a job of the call, with its own news, but runs as the next turn of the chat the first made, on the relay (notifier 0.78, `joins_call`) and on the iPhone alike. The call is saved as its own, as Watch calls are. A request still waiting its turn when the call ends goes no further, as a phone call's (2026-10-25, #1252, notifier #369).
- In a chat with a saved call, the voice button resumes that call (2026-10-16, #679).
- A call always takes over a chat that Desktop holds, whatever the setting, and "Take over automatically" is on by default (2026-10-21, #1066).
- Classic can't start while a reply runs; live calls start beside it (2026-10-18, #767).
- The chat's voice button does what the user picks: Live call, Voice message or Dictation, for all profiles or per profile (2026-10-22, #1134).
- A start that was stopped, or that a newer start replaced, changes nothing when its checks answer late, in every voice mode; a CarPlay start waiting for Hermes stops quietly when the voice mode changes, and the next tap starts the new mode (2026-10-24, #1223).
- A chat picked from CarPlay's list shows Thinking while it opens. A live call (every live mode) waits at most 3 seconds for the phone to show that chat, then starts attached to it while the phone goes on opening it; Classic talks in the open chat, so it waits for the open. A start that never began (Hermes dropped just before it) leaves the car on Ready, or Error when Hermes is gone, never on Thinking (2026-10-27, #1370, from #1362).
- CarPlay starts every live mode the profile can be set to, Local Live in agent mode (Live > Local) included, and its voice list saves the mode as Settings > Voice > Voice mode does. Classic's hands-free option on the speech server runs there as on the phone, on Local Live's controller with each turn going to Hermes, and is listed as Classic; a call from Hermes on it opens classic voice, which the car follows (Eric 2026-10-27, #1378, from #1376).

**Open gaps**
- Group rooms have no voice button setting, and the Watch and CarPlay don't follow it (#1134).
- When a Classic call can't take over its chat, it shows a generic error (#1066).

**Checked:** 2026-10-27, #1378 (CarPlay starts Local Live, agent mode and Classic's hands-free option, #1376); 2026-10-27, at #1370 (a chat picked in CarPlay shows Thinking, and a live call waits at most 3 s for the phone to open it); 2026-10-26, at #1319 (Home's main button points to its own entry); 2026-10-26, #1247 (the Watch broker's start answers keep Conduit running through BackgroundTaskHold); 2026-10-25, at #1252: an unattached phone or CarPlay call takes its first ordinary request's chat, and a Watch call runs its later ordinary jobs there (notifier #369); 2026-10-25, #1261, the chat-open-elsewhere code moved to its own entry; Qwen starts through the shared controller, at #1182, carried in #1235; 2026-10-24, at #1223, for a start's late answers and CarPlay's mode switch; 2026-10-23, seeded from main at 64d53c3.

## LAA staff avatars and in-app calls

The LAA build's employee chat header, avatar and in-app call presentation.

**Siblings:** employee chat header and voice setting · the employee introduction (from the header's
mascot and the empty chat's) · employee widget Call · call screen · return-to-call bar ·
the call engine the Mac chooses (Local Live, Gemini Live; never GPT-Live) · the Bridge's
`GET /v1/calls/engine` · the Watch's employee call · native CallKit presentation · group rooms (their header opens the
room's information: a room has no one employee to introduce) · the upstream App Store
build (keeps its own chat and call controls)

**Code**
- Staff names, bundled assets and playback conditions: `Conduit/LAA/Staff/StaffAssets.swift`, `Conduit/LAA/Staff/StaffAvatarView.swift`, `Conduit/LAA/Staff/StaffMascotView.swift`, `Conduit/LAA/Design/LAAAppActivity.swift`, `project-laa.yml`, `project-personal.yml`
- The always-playing thinking loop's art compensation (generated still/thinking alpha bounds; staff without a thinking clip keep identity): `Conduit/LAA/Staff/StaffArtMetrics.swift`, `scripts/laa/staff_3d/measure_art_bounds.swift` (`--check`), `scripts/laa/test-staff-motion.swift`, `ConduitTests/LAAStaffMotionMachineTests.swift`
- Profiles the app seats nowhere (the contractors, since 2026-11-26): `Conduit/LAA/Staff/StaffAssets.swift` (`LAAStaff.isHidden`), `Conduit/Services/AppState+WidgetLaunch.swift`, `Shared/Widgets/WidgetLaunchLink.swift`, `Conduit/Watch/LAAWatchAskService.swift`, `scripts/laa/brand-bundle.py` and `scripts/laa/testflight.sh` (a leftover `LAA_DOTS_CALL_URL` never reaches the app)
- Chat header, composer controls, photo glass and unavailable reasons: `Conduit/LAA/Staff/LAAEmployeeChatToolbar.swift`, `Conduit/Views/V2/V2ConversationScreen.swift`, `Conduit/Views/Components/ComposerBar.swift`, `Conduit/LAA/Backgrounds/LAAConversationBackground.swift`
- Employee introduction (mascot, role, motto, duty, call voice, the conversation's information) and its two entries: `Conduit/LAA/Staff/LAAStaffIntroView.swift`, `Conduit/LAA/Staff/LAAEmployeeChatToolbar.swift` (`LAAEmployeeHeader`), `Conduit/Views/ChatView.swift` (`EmptyChatState`), `ConduitUITests/LAAStaffCallUITests.swift`, `ConduitUITests/LAABackgroundAndGroupUITests.swift`
- Call state, failure classification/recovery policy, existing voice adapter, controls, route labels, return bar and voice settings: `Conduit/LAA/Call/LAACallFailure.swift`, `Conduit/LAA/Call/LAACallModel.swift`, `Conduit/LAA/Call/LAAEmployeeVoiceControl.swift`, `Conduit/LAA/Call/LAAEmployeeCallView.swift`, `Shared/LocalLive/LocalLiveSession.swift` (`maximumReconnectAttempts` 6 under `LAA_BUILD`), `Conduit/LAA/LAAAppShell.swift`, `Conduit/Views/RootView.swift`, `Conduit/Views/VoiceSettingsView.swift`
- The call's plan (employee profile, voice, engine/route) and voice selection: `Conduit/LAA/Call/LAAEmployeeCallPlan.swift`, `Conduit/Services/AppState.swift` (`laaStaffCallPlan`, `laaEmployeeCallPlan`)
- The engine/route the Mac chooses, read before each call and kept for when the Bridge is away: `Conduit/LAA/Call/LAAStaffCallEngine.swift`, `bridge/src/routes/calls.mjs`, `bridge/test/calls.test.mjs`, `bridge/test/calls-haru.test.mjs`, `bridge/README.md`, `docs/laa/EMPLOYEE-CALLS.md`
- Local Live voice-turn marking, fire-and-forget `laa.voice.prepare` prewarm behind `gateway.ready`'s `laa_voice_prepare`, and content-free call-start `LiveCallTrace` marks (Local Live): `Conduit/Services/HermesClient.swift` (`laaHasVoicePrepare`, `prepareVoiceSession`, `sendPrompt` `voice_turn`), `Conduit/Services/AppState.swift` (`scheduleLAALocalLivePrewarmIfNeeded`, `localLiveTurns`, `localLiveController`), `Conduit/Voice/LiveCallTrace.swift` (`beginPending`, `notePending`, `LAALocalLiveTracingSocket`, `LAALocalLiveTracingOutput`), `ConduitTests/LAACallVoiceRouteTests.swift`
- Local Live employee speech settings and tool receipt validation: `Conduit/LAA/Settings/LAAStaffVoiceSettingsView.swift`, `Conduit/LAA/Bridge/LAAStaffVoiceSettings.swift`, `bridge/src/routes/calls-voice-settings.mjs`, `Conduit/Voice/LocalLive/LocalLiveReceipt.swift`. Legacy opt-in migration and inert compatibility: `Conduit/LAA/Call/LAAHaruOptIn.swift`, `Conduit/LAA/Call/AppState+LAAHaruCall.swift`, `ConduitTests/HaruLiveVoiceTests.swift`
- GPT-Live kept out of the LAA build (not offered, not enabled, not resumed): `Conduit/Voice/VoiceModeChoice.swift`, `Conduit/Views/VoiceModeMenu.swift`, `Conduit/Services/AppState.swift` (`isGPTLiveEnabled`, `configuredLiveVoiceEngine`, `resumeVoiceCall`), `Conduit/Watch/WatchDirectBroker.swift`
- Employee call identity (the employee's name ahead of the host's generic persona) and by-name greeting; a live call keeps the chat connection recovering off screen: `Conduit/LAA/Call/LAAEmployeeCallPlan.swift`, `Conduit/Services/AppState.swift` (`makeDirectLiveController`, `liveVoiceStyle`, `localLiveCallUsesAgent`, `liveCallKeepsTransport`), `ConduitTests/LAAStaffCallTransportTests.swift`
- What a call and Read Aloud speak, without emoji and kaomoji: `Shared/Widgets/LAASpokenWords.swift`, `Conduit/LAA/Call/LAAEmployeeCallPlan.swift`, `Conduit/Voice/SpokenTextFilter.swift`, `ConduitTests/LAAStaffThinkingTests.swift`
- LAA-only native presentation: `Conduit/LAA/Call/LAACallKitPresentation.swift`, `Conduit/Voice/HermesNativeCalls.swift`, `Conduit/Services/AppState.swift`
- Catalyst fallback and checks: `Conduit/LAA/Mac/LAAMacUnavailable.swift`, `ConduitTests/LAAMacCatalystTests.swift`
- Fake-driven UI, recovery, and state tests: `Conduit/LAA/Call/LAAStaffCallFixture.swift`, `ConduitTests/LAAStaffCallTests.swift`, `ConduitTests/LAAEmployeeCallRecoveryTests.swift`, `ConduitTests/LAAStaffAvatarAudioTests.swift`, `ConduitTests/LAAConversationHeaderSnapshotTests.swift`, `ConduitTests/LAAEmployeeCallPlanTests.swift`, `ConduitTests/LAAEmployeeCallContinuityTests.swift`, `ConduitUITests/LAAStaffCallUITests.swift`, `ConduitUITests/LAABackgroundAndGroupUITests.swift`, `scripts/laa/test-call-recovery.swift`, `docs/laa/findings/2026-12-06-call-disconnect-audit.md`

**Rulings**
- Use the adopted staff assets, falling back to the existing avatar or initials when a staff asset is missing. The default profile uses the LAA mark.
- The staff are the eight adopted mascots, drawn with no disc or ring around them. Each has a muted alpha loop in the chat header and on the call. On the call and in the employee introduction a drag turns the mascot through 360 degrees of pre-rendered frames; a flick carries on, and left alone it comes back to face the viewer and the loop resumes. It turns left and right only. An employee's picture everywhere in the app is the bundled mascot, not the Hermes profile picture. The loop runs at 1.4x while the employee answers in chat or speaks on a call. The classic voice engine has no speaking state, so its call stays at normal speed and reacts through the microphone level. The mascot squashes with the same level as the ring.
- The contractors, Monet（Dots） and Muse (薬用石鹸), left the app on 2026-11-26 (owner): their profiles (`laa-monet-dots`, `laa-soap`) match no `LAAStaff` case, so no list, header, call, widget, Watch ask, group choice or link reaches them, and the Dots call link left the app and the release. Hidden, not deleted: their conversations stay on the Mac's Hermes host. The Monet call button is the in-app call to Monet and never opened Dots.
- Dots (派遣社員, `laa-monet-dots`) was re-seated as a text-only Chat, a `dots-max` New Session choice and a Chat "Dots · Routines" sheet on 2026-12-12, and retired from Hortensia again on 2026-12-14 (owner: "もうDotsはHortensiaからは消していいよ。重くなるだけよね。"): the `monetDots` staff case, the Routines sheet and the Bridge `/v1/routines/dots` route were removed, the Bridge never offers the `dots` harness, and the Dots mascot assets left the bundle (restore from git history before 2026-12-14). The local dots-bridge `send_to_app` receiver used directly by ChatGPT.app is not part of the app and keeps running (hq/tools/DOTS.md).
- The muted loop runs only while visible and active, after disconnecting from system audio. Reduce Motion, Low Power Mode, scrolling and platforms unable to disconnect use the still, so opening a chat does not take over another app's audio.
- A photo background uses the shared photo scope to give the employee header clear glass and a dim backing; other backgrounds keep the existing header appearance.
- The header uses the bar's own slots: the employee name in the title slot, bounded so the bar keeps it on the screen's center, and the call button and conversation menu as one trailing item, so the system draws one glass with Back's margin. A group room does the same with its title and call button (2026-11-02, laa/chat-ui). On Mac the call button and menu are two items, since its bar turns an item holding a menu into that menu and the call button opened it (2026-11-09, laa/dots-phone-mac). At 375 points and accessibility text sizes, the employee name takes priority over the decorative avatar and status; the full status stays in its accessible label and detail sheet. Back keeps its native control and interactive pop gesture.
- Tapping the chat header's mascot, or the empty chat's, opens the employee's introduction: the mascot at 248 points on a hairline orbit to turn with a finger, the name, the role, a motto and what the employee takes on (shortened from the role's HQ definition, adding no duty), the call voice, and the conversation's information (background, search, past conversations, model, connection) pushed from its last row with Done. Rows are ruled, not boxed. This restores the sheet the header opened before the 2026-11-11 stage 2 header moved the conversation menu there (owner, 2026-11-11).
- The header's mascot is 66 points, larger than the 44-point controls beside it: it stands taller than the bar's slot without changing the bar's height. The Chats list draws Monet at 56 points and each employee at 48 (the owner, 2026-11-09: the characters larger in chat).
- The in-call screen retains its originating conversation. A native call uses the system audio-route picker and shows the current route; other calls use the existing speaker control. When no measured level is available the ring stays still.
- The call screen follows the selected light or dark appearance using the v2 background, text, surface and control tokens; either the top back control or Chat returns to the originating conversation.
- Voice uses the existing phone-call start and end paths. A Live provider's existing consent sheet is answered before starting.
- LAA presents existing voice calls from chat, Siri and Shortcuts in the same LAA call screen. The current engine and CallKit ownership are retained, and a minimized call can be reopened from any tab. The upstream call sheets are excluded from the LAA build.
- LAA hides the old call-orb animation setting because its call screen does not use that preference; the upstream setting remains available.
- Employee calls from the chat, the widget and the Watch run on the engine the Mac chooses, never on GPT-Live (owner, 2026-11-28, D-42: LAA has no GPT contract). The Bridge's `GET /v1/calls/engine` answers the order and which engines are on; the app holds no choice of its own, so switching engines is a change on the Mac, not an app release. Local Live is on: the host's speech server hears and speaks, and each turn runs in the employee's own Hermes chat with its model, persona and tools. Gemini Live is implemented behind the switch and off, waiting for the Google AI Ultra contract and the Gemini API key; its key stays on the Hermes host, which mints a single-use token per connection. The app reads the answer just before a call (at most 2 s; the last answer when the Bridge is away, Local Live before the first), then takes the first engine in the order that is on and can connect: Gemini Live turned on before its host is ready, or before the owner allowed it to hear the call, starts that call on Local Live. With no engine on, the call does not start and says so; it never falls to another engine. The call uses the employee's profile whatever the workspace's voice setting; on Gemini Live a missing SOUL persona stops the call. The employee detail's voice picker exists only where the engine has voices (Gemini Live, a different default for each of the seven); Local Live speaks in the speech server's voice. The default profile keeps its existing voice behavior, without GPT-Live: the mode menu omits it and a GPT-Live setting an older build saved reads as off.
- The header's phone is a chat's one call entry: the composer has no mic or voice button (owner, 2026-11-09). It uses the employee call path, including a saved call's resume. Health, location and phone permissions, live style and recorded or resumed calls follow the employee's profile; an expired call cannot start a later request under a different profile. Persona failures distinguish a missing plugin route from a missing persona or connection failure.
- A CarPlay start, chat pick or End cannot adopt or discard an employee plan while the phone is waiting for CallKit. A plan is cleared only by its own engine's call ending, so another engine's teardown at a call's start cannot drop it.
- While an employee's call is pending, LAA's default-profile phone call entries are disabled and explain that another call is in progress. They become available again when the plan clears; an existing minimised call can still be reopened.
- The native provider uses the bundled LAA mask and staff names for outgoing calls; unknown profiles keep their existing name. On iOS 14 and later the system takes the provider name from the app display name.
- The LAA Mac Catalyst build does not offer system CallKit calls. It keeps the existing in-app voice start and controls without waiting for a system call.
- CallKit recents remain off because a recents entry cannot yet start a call back.
- Haru is retired regardless of saved consent, promotion or auto-start flags. Authenticated `GET`/`PATCH /v1/calls/voice-settings` exposes only employee Local Live speech choices and runtime state. The local proxy pins Irodori-TTS or Qwen3-TTS and Whisper or Haas for each call. All Staff posts require a matched receipt, not a spoken claim. A failed All Staff lookup (`read`, `followups`) is reported as a failed lookup, never as an unconfirmed post, and a later successful lookup of the same kind lets the answer be spoken; denials and posts keep their own outcome (`scripts/laa/test-local-live-receipt.swift`).
- Local Live staff turns send `voice_turn: true` (`surface: "voice-live"`) on both open-chat composer and background paths so Hermes routes only spoken turns to `auxiliary.voice_chat` (controlled on Mac in `/Users/laa/hq/harness/models.json` `employees.voice`) without the app ever calling `config.set` or altering the chat's model/effort; on a `4000` refusal it resends once without `voice_turn` and does not retry again. When the gateway advertises `laa_voice_prepare: true`, Local Live staff calls with an attached chat fire `laa.voice.prepare` once asynchronously without delaying call start or greeting (never for Gemini Live or calls without a chat). Content-free `LiveCallTrace` marks record engine read, prewarm status, socket open, first transcript, first reply delta, first audio (Local Live).
- Call recovery and call-screen 3D sizing (2026-12-06, laa/call-recovery-20261206 merged via laa/phone-priority-20261207): the call screen renders the staff mascot at 280 pt inside a 288 pt frame (`surface: .call`). Every call failure is classified into one of 11 fixed Japanese `LAACallFailureCause` messages without exposing raw server text. Local Live plans poll `localLiveClient.status()` for up to 35 s (1.5 s interval, showing `音声サービスを起動しています…`) before placing the call (`pluginMissing` and non-transient causes fail immediately). An unscheduled `.idle` within 2 s of open or during auto-restart reports `.connecting`. One CallKit-safe automatic in-place Local Live restart (via `laaCallHandoff` and `voicePlacedCalls.canStartVoice`) runs within the 35 s startup budget for transient failures. Retryable failures expose one primary `再接続` button (`laa.call.retry`) calling `LAAEmployeeCallCoordinator.retry()` with a fresh context ID and no second consent prompt. Under `LAA_BUILD`, `LocalLiveSession.maximumReconnectAttempts` is 6 (31 s backoff).
- What a call or Read Aloud speaks drops emoji, kaomoji and decorative symbols and keeps the words (がおー, ﾌﾝｽ): the employee's persona text, the chat history handed to the call, and `SpokenTextFilter.speakable` in the LAA build, all through `LAASpokenWords.strip`. The call identity asks the employee to speak Japanese in their own SOUL voice, friendly and brief, conclusion first, and never to say emoji or kaomoji aloud (owner, 2026-11-26, D-01, laa/staff-persona, replacing "calm, polite and brief"). The speech server or the voice model produces the audio itself, and the persona text comes from Hermes' `conduit_push` personality route: the app controls only these inputs. The call identity names no engine, model or product.

**Open gaps**
- Receiver, speaker, Bluetooth routing and native call presentation still need the requested real-device checks; the UI flow tests use a fake control because CallKit does not run in the simulator.
- Check on a physical iPhone that music continues when opening a chat and the mascot loop displays correctly, including its speed-up while answering and speaking.
- Mac Catalyst keeps the mascot still, because the idle audio rule has no disconnect there; on a call only the level squash moves it. The turn does not touch audio and works there too (not yet run on a Mac).
- A physical Local Live call for each employee's profile has not been run since calls left GPT-Live (2026-11-28): no build, simulator or device check was part of that change.
- Gemini Live employee calls (phone and Watch) are unverified until the Google AI Ultra contract and the Gemini API key exist; the host also needs `CONDUIT_GEMINI_LIVE_API_VERSION=v1beta` for single-use tokens.
- The call screen's Listening and Thinking states were driven by the GPT-Live controller only; an employee call now shows Ready while connected, and no note when the host does not confirm the chosen voice.
- The upstream GPT-Live engine, its Settings rows and its tests are still compiled into the LAA build, unreachable; removing them from the build needs a build-verified change.
- If a displayed native call ends during audio activation, the existing path does not expose whether it was hung up or timed out: the screen returns to the chat in both cases.

- Whether the contractors' Hermes profiles and history on the host are kept or removed is the owner's call (hidden only, 2026-11-26).
**Checked:** 2026-12-18, d2700f7d0 (retired route, local speech and receipts); 2026-12-07, laa/hortensia-remaining-int-20261207 (always-playing staff thinking loop with `StaffArtMetrics` compensation; chat header 3D 82/70 pt with name overlap 15/11; `monet-uncensored` hard-pinned to Local Live and fail-closed Haru exclusion on the Bridge; `scripts/laa/test-staff-motion.swift`, `measure_art_bounds.swift --check`, bridge `npm test`); 2026-12-07, laa/phone-priority-20261207 (integrated 752312a17 call failure classification, 35 s Local Live readiness wait, CallKit-safe automatic restart, one-tap retry, LocalLive 6 retries, Haru 15 s handshake, call mascot 280 pt with ed7d10c9f `laa.voice.prepare` prewarm and `LiveCallTrace`; `scripts/laa/test-call-recovery.swift`, `laa-app-gate pre`/`post` hortensia); 2026-12-06, laa/call-prewarm-20261206 (`laa_voice_prepare` flag + fire-and-forget `laa.voice.prepare` on Local Live staff call start, content-free `LiveCallTrace` marks for Haru & Local Live, non-contamination regression suite `ConduitTests/LAACallVoiceRouteTests.swift`, Haru guardrails intact; `bridge/test/calls-haru.test.mjs`, `bridge/test/calls.test.mjs`, `scripts/check-feature-map.py`, `laa-app-gate pre`/`post` hortensia); 2026-12-06, 7941025bb (Haru strict per-staff voice slots, `POST /v1/calls/haru/start` single-flight with CU cap, `autoStart`/`excludedStaff`/`requireStaffVoice` config, Settings start/stop + readiness count + promoted copy; `bridge/test/calls-haru.test.mjs`, `bridge/test/calls.test.mjs`, `HaruLiveVoiceTests`, `laa-app-gate pre`/`post` hortensia); 2026-11-28, 9fa659635 (employee calls leave GPT-Live: the engine comes from the Bridge's `GET /v1/calls/engine`, Local Live on, Gemini Live off until the contract and key exist; parse checks and `bridge/test/calls.test.mjs` only, no build); 2026-11-26, laa/staff-persona (spoken form of call inputs and Read Aloud, call identity voice; `LAAStaffThinkingTests`); 2026-11-26, laa/duet (contractors hidden: their rows, Dots call link, fixed runtime and widget/Watch/link routes removed; `LAAStaffCallTests`, `LAAStaffPlacementTests`, `LAAChatFastTests`, scripts unittest); 2026-11-11, laa/chat-intro-width on 3b6a6892 (the introduction restored from the header and the empty chat's mascot; conversation information one row in; UI tests moved to it); 2026-11-09, laa/dots-phone-mac (Mac: call button and menu as separate bar items, read back through the Mac's accessibility tree); 2026-11-09, laa/chat-composer-dots-cron (Dots' phone hand-off; the phone as the one call entry, fixture UI tests moved to it); 2026-11-09, laa/app-polish-1109 on fdd24c03 (larger header and list mascots; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-11-06, laa/staff-3d-1106 (360-degree turn on the simulator; physical iPhone pending); 2026-11-06, laa/staff-mascot-1106 (mascot assets, active speed; physical iPhone pending); 2026-10-31, BUS-322 (Catalyst fallback; real Mac call pending); 2026-11-02, laa/fixes (narrow header snapshots; pushed Back UI verification pending); laa/chat-ui (header in the bar's own slots); 2026-10-30, based on 7efd7f90 (Task 11c; device checks pending); c9500886 (photo header); 2026-10-29, a3cd48ef (outgoing integration).

## Switching voice mode in a call

The voice mode menu on a call screen: it ends the call and starts again in the
mode picked, in the same chat, and Voice settings keep the new mode.

**Siblings:** the mode capsule under a live call's title (Gemini, Qwen, Grok,
GPT-Live, Local Live) · Classic's mode capsule · a failed live call's Switch
voice button · Voice settings' mode picker · CarPlay and the Apple Watch (no
mode menu)

**Code**
- Menu and capsule: `Conduit/Views/VoiceModeMenu.swift` (VoiceModeMenu, VoiceModeCapsule), `Conduit/Voice/VoiceModeChoice.swift` (VoiceModeSwitch)
- The switch: `Conduit/Services/AppState.swift` (voiceModeSwitch, switchVoiceMode)
- Live call screen: `Conduit/Views/LiveVoiceCallSheet.swift` (VoiceModeCapsule under the title; LiveVoiceCallModeMenuButton on a failed call), shown from `Conduit/Views/GeminiLiveViews.swift` and `Conduit/Views/GPTLiveViews.swift`
- Classic: `Conduit/Views/VoiceConversationSheet.swift` (VoiceModeCapsule), shown from `Conduit/Views/RootView.swift`
- Tests: `ConduitTests/AppStateVoiceCapabilityTests+VoiceModeSwitch.swift`

**Rulings**
- Picking the call's own mode leaves the call as it is, except a hands-free Local Live call listed as Classic, which moves (VoiceModeSwitch.movesOnCurrent).
- A failed live call offers Switch voice beside Try again, so a mode that keeps refusing (a plan's limit, a provider's outage) needn't end the conversation (#964).
- Switch voice is a round button like the call's others: only the glyph is the menu's label, and the caption sits under it, hidden from VoiceOver since the menu carries the name. On iOS 26 a menu draws its glass over its whole label, so a caption inside it made a large slab that clipped the caption (2026-10-27, #1355).

**Open gaps**
- CarPlay and the Watch have no mode menu: a call there changes mode only through Voice settings.
- Switch voice's caption no longer opens the menu; only the round glyph does (#1355).

**Checked:** 2026-10-27, added at #1355 (Switch voice on a failed call is a round button).

## LAA five-tab shell

The LAA iPhone and Mac Catalyst build's top-level navigation, Bridge pairing, Brain and Usage tabs.

**Siblings:** the existing Chats list, sessions and group rooms · Hermes login
and offline chats · LAA Settings ·
notifications and in-app links · the four Bridge-backed tabs · the upstream
App Store build · the Bridge API, Brain and Usage data contracts · Work's weekly gauge and the LAA employee widget · `docs/laa/USAGE.md` (no Watch, CarPlay or notifier Usage surface)


**Code**
- Shell and settings: `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/LAATab.swift`, `Conduit/LAA/LAABridgeStatus.swift`, `Conduit/LAA/Settings/LAAMacSettingsCard.swift`, `Conduit/LAA/LAAColors.swift`, `Conduit/LAA/LAACopy.swift`, `Conduit/LAA/LAASettingsAction.swift`, `Conduit/Views/AuxiliaryViews.swift`
- Design tokens and checks: `Conduit/LAA/Design/LAATokens.swift`, `Conduit/LAA/Design/LAAGlass.swift`, `Conduit/LAA/Design/LAAComponents.swift` (segment control), `ConduitTests/LAADesignTokensTests.swift`, `ConduitUITests/LAAShellNavigationUITests.swift`, `docs/laa/DESIGN.md`
- Kit Appearance and shared palette: `Conduit/LAA/Settings/LAAAppearanceThemes.swift`, `Conduit/LAA/Settings/LAAAppearanceSettings.swift`, `Conduit/LAA/Design/LAAColorValues.swift`, `Conduit/Views/AuxiliaryViews.swift`, `Vendor/LAAKit/Sources/`, `project-laa.yml`, `ConduitTests/LAAAppearanceThemeTests.swift`
- 2026-12-13: The 56 pt tab track keeps its layout and hit area. `Vendor/LAAKit/Sources/LAAKit/TabBar/LAATabLens.swift` raises the native lens on tap and horizontal slide. `Vendor/LAAKit/Sources/LAAKit/Resources/LAATabLens.metal` refracts the actual artwork, not cached screenshots. A vertical pull keeps its own axis; reduced motion or transparency keeps the mark flat.
- Glass tab bar and its settings card (iPhone), sidebar app entry (Mac): `Conduit/LAA/TabBar/LAAGlassTabBarHost.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacSidebar.swift`, `Vendor/LAAKit/Sources/LAAKit/TabBar/`, `Conduit/LAA/Owner/LAAOwnerAvatarStore.swift` (the profile picture in the right capsule), `ConduitUITests/LAAGlassTabBarUITests.swift`
- Fit Window and month dates: `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`, `Conduit/LAA/Mac/LAAMacCommands.swift`, `Conduit/LAA/Mac/LAAMacWindow.swift`, `Conduit/LAA/Today/LAATodayView.swift`; tests: `ConduitTests/LAAMacCatalystTests.swift`, `ConduitTests/LAATodayAX5Tests.swift`, `ConduitUITests/LAAMacShellAppearanceUITests.swift`, `ConduitUITests/LAAMacShellUITests.swift`
- Read-only plugin status and checks: `Conduit/LAA/Design/LAAPluginStatusView.swift`, `Conduit/LAA/Design/LAAPluginUITestFixture.swift`, `Conduit/Views/ConduitPluginViews.swift`, `Conduit/Views/Capabilities/CapabilityPluginsTab.swift`, `Conduit/Views/AuxiliaryViews.swift`, `Conduit/Services/AppState+FinishSetup.swift`, `ConduitTests/LAAPluginPolicyTests.swift`, `ConduitUITests/LAAPluginPolicyUITests.swift`
- Server availability copy and checks: `Conduit/LAA/Design/LAAServerAvailabilityCopy.swift`, `ConduitTests/LAAStaffCallTests.swift`, `ConduitTests/LAACompactAvailabilitySnapshotTests.swift`
- Pairing and Usage: `Conduit/LAA/LAABridgeClient.swift`, `Conduit/LAA/LAAPairingView.swift`, `Conduit/LAA/LAABridgeConnectPrompt.swift` (the shared not-connected notice of Doc, Drive and Astrantia), `Conduit/LAA/LAADeviceBuildReporter.swift`, `ConduitTests/LAADeviceBuildReporterTests.swift`, `bridge/src/routes/devices.mjs`, `bridge/test/device-build.test.mjs`, `bridge/src/usage/proxy.mjs`, `bridge/test/usage-sources.test.mjs`, `Shared/Widgets/LAAUsageReading.swift`, `Conduit/LAA/Usage/LAAUsageModels.swift`, `Conduit/LAA/Usage/LAAUsageState.swift`, `Conduit/LAA/Usage/LAAUsageView.swift`, `Conduit/LAA/Usage/LAAUsageCards.swift`, `ConduitTests/LAAUsage/LAAUsageV2ModelTests.swift`, `ConduitTests/LAAUsage/LAAUsageV2SnapshotTests.swift`, `ConduitTests/LAAUsage/LAAUsageFixtures.swift`, `ConduitTests/LAAUsageStateTests.swift`, `ConduitTests/LAAUsageWidgetTests.swift`, `ConduitTests/LAAUsageWidgetSnapshotTests.swift`, `ConduitTests/LAAUsageViewSnapshotTests.swift`, `ConduitUITests/LAAUsageUITests.swift`, `scripts/laa/usage-ui-fixture.mjs`, `scripts/laa/test-bridge-client.swift`, `scripts/laa/test-bridge-timeout.py`
- Capacity collection and checks: `bridge/src/usage/capacity.mjs`, `bridge/test/capacity.test.mjs`, `ConduitTests/LAACapacityModelTests.swift`
- Assets and Drive: `Conduit/LAA/Assets/`, `Conduit/LAA/Drive/`, `bridge/src/routes/drive.mjs`, `bridge/src/drive/`, `ConduitTests/LAAAssetsTests.swift`, `ConduitTests/LAADriveRangeTests.swift`, `ConduitTests/LAACompactDriveSnapshotTests.swift`, `ConduitUITests/LAAAssetsUITests.swift`, `bridge/bench/README.md`, `docs/laa/DRIVE-PLAYER-API.md`
- Astrantia intake and capability-driven Atelier: `Conduit/LAA/Studio/`, `Conduit/LAA/Studio/LAAAtelierComposer.swift`, `Conduit/LAA/Studio/LAAAtelierIrisCraftView.swift`, `Conduit/LAA/Studio/LAAAtelierGallery.swift`, `Conduit/LAA/Studio/LAAAtelierSession.swift`, `Conduit/LAA/Studio/LAAStudioWorks.swift`, `bridge/src/studio/`, `bridge/src/routes/studio.mjs`, `bridge/test/studio.test.mjs`, `bridge/test/studio-v2.test.mjs`, `bridge/test/studio-atelier.test.mjs`, `ConduitTests/LAAStudioTests.swift`, `ConduitTests/LAAStudioV2Tests.swift`, `ConduitTests/LAACompactStudioSnapshotTests.swift`, `ConduitUITests/LAAStudioUITests.swift`, `scripts/laa/studio-ui-fixture.mjs`
- Astrantia navigation and intake: Atelier, Works, Drive, and Library share the switcher in `Conduit/LAA/Assets/LAAAssetsView.swift` on iPhone and Mac. Atelier sends only the selected advertised media/engine; the Studio authors document, diagram, and web requests on the Mac. Bridge preserves queued request identity, while previews and review recovery stay scoped to the paired Mac. Contract fixture: `scripts/laa/test-studio-v2-client.swift`.
- Brain: `Conduit/LAA/Brain/LAABrainCopy.swift`, `Conduit/LAA/Brain/LAABrainView.swift`, `Conduit/LAA/Brain/LAABrainHierarchy.swift`, `Conduit/LAA/Brain/LAABrainNoteView.swift`, `Conduit/LAA/Brain/LAABrainCreateView.swift`, `Conduit/LAA/Brain/LAABrainLocalCreateView.swift`, `Conduit/LAA/Brain/LAABrainFolderStore.swift`, `Conduit/LAA/Brain/LAABrainManageNoteView.swift`, `Conduit/LAA/Brain/LAABrainModels.swift`, `Conduit/LAA/Brain/LAABrainData.swift`, `Conduit/LAA/Brain/LAABrainPendingStore.swift`, `ConduitTests/LAABrainTests.swift`, `ConduitTests/LAABrainLocalVaultTests.swift`, `ConduitTests/LAACompactDocSnapshotTests.swift`, `ConduitUITests/LAABrainUITests.swift`, `docs/laa/BRAIN-WRITE.md`, `Conduit/LAA/Brain/LAAMarkdownModel.swift`, `Conduit/LAA/Brain/LAAMarkdownStyler.swift`, `Conduit/LAA/Brain/LAAMarkdownTextView.swift`, `Conduit/LAA/Brain/LAAMarkdownFormatBar.swift`, `Conduit/LAA/Brain/LAAMarkdownTableEditor.swift`, `Conduit/LAA/Brain/LAAMarkdownDocumentModel.swift`, `Conduit/LAA/Brain/LAAMarkdownEditor.swift`, `ConduitTests/LAAMarkdownEditorTests.swift`
- Canonical toolbar chrome, numeric notification badges, and profile theme switcher: `Conduit/LAA/Design/LAAChromeIconButton.swift`, `Conduit/LAA/Design/LAAGlassActionButton.swift`, `Vendor/LAAKit/Sources/LAAKit/Components/LAANotificationBadge.swift`, `Vendor/LAAKit/Sources/LAAKit/TabBar/LAASettingsCard.swift`, `Vendor/LAAKit/Tests/LAAKitTests/NotificationBadgeTests.swift`.
- Doc root pins and Recents, local image insertion, editing regressions, and reading position: `Conduit/LAA/Brain/LAABrainRootRows.swift`, `Conduit/LAA/Brain/LAABrainLocalVault.swift`, `ConduitTests/LAAMarkdownInteractionTests.swift`, `Conduit/LAA/Brain/LAABrainReadingPosition.swift`, `scripts/laa/test-doc-addendum.swift`
- Integration and contracts: `Conduit/ConduitApp.swift`, `Conduit/Views/RootView.swift`, `Conduit/Views/V2/V2ChatsView.swift`, `Conduit/Views/V2/V2ProjectPage.swift`, `Conduit/Views/UsageSettingsViews.swift`, `project-personal.yml`, `docs/laa/BRIDGE.md`, `docs/laa/USAGE.md`
- LAA Catalyst window, paste alternative, entitlements and release: `Conduit/LAA/Mac/LAAMacWindow.swift`, `Conduit/LAA/Mac/LAAMacUnavailable.swift`, `project-laa.yml`, `scripts/laa/entitlements/Hortensia-mac.entitlements`, `scripts/laa/entitlements/HortensiaNotificationService-mac.entitlements`, `scripts/laa/mac-release.sh`, `scripts/laa/mac-signing-keychain.py`, `scripts/laa/mac-profiles.py`, `scripts/laa/test-mac-release.py`, `ConduitTests/LAAMacCatalystTests.swift`

**Rulings**
- Glass tab bar numeric badges (`LAAGlassTabBar.badge`, e.g. Work's open-decision count on iPhone) return `LAANotificationBadge` directly with `.accessibilityHidden(true)` before `.alignmentGuide(.trailing)` / `.alignmentGuide(.top)` (no `if count > 0` Optional wrapper inside `.overlay(alignment: .topTrailing)`), so SwiftUI applies both guides and anchors the badge to the icon's top-right shoulder inside the 56 pt capsule instead of dropping it over the icon's center (2026-12-11, laa/tabbar-badge-anchor-20261211).
- Doc's back pill (`LAADocBackButton`, folders, notes and the save editor) shows its parent's name whole: the label keeps its own width instead of taking the iPhone navigation bar's narrow leading-item proposal, which cut "Doc" and every folder name down to "…" (2026-12-11, laa/doc-back-title-20261211). A parent name longer than 12 characters is shortened in code to 11 and "…" (`LAABrainHierarchy.backLabel`).
- Doc, Drive and Astrantia show one not-connected notice, `LAABridgeConnectPrompt` (2026-12-10, laa/connect-prompt-20261210): its text follows the link's status (unpaired, revoked, unauthorized, Keychain read error; Astrantia's Studio permission text only while paired), a Keychain read error offers `もう一度読み込む` instead of a pairing, and the pairing button reads `Connect to Mac` with each tab's existing identifier. Work's centered notice and Usage's row keep their own layout and copy for now (Usage's row still says `Connect`; aligning it is open).
- Five LAA Kit palette sets (Settings › Appearance), shared with widgets via the launcher App Group. Icon-only iPhone tabs keep accessible labels and badges. Catalyst offers Fit Window in the sidebar toolbar and Window menu (Option-Command-0). Particle orbs and shared chrome use kit tokens; month dates stay on one line at large text sizes.
- Only the LAA overlay enables the shell. Chats uses Conduit's existing list,
  conversation and room screens; individual chats, calls and documents hide the
  system tab bar. The other tabs remain accessible while Hermes is unpaired.
  Design v2 uses English top-level labels, retaining the `source` identifier.
  The iPhone bar is the LAA Kit glass tab bar (2026-11-26, owner): two Liquid
  Glass capsules in one container, icon-only tabs and Hortensia's icon. The
  icon expands into the settings card (Mac mini state and reconnect, Mode,
  Theme, Notifications, then Settings); outside taps collapse it. TabView keeps
  the tab roots resident with its system bar hidden; screens that hid the
  system bar call `laaHidesTabBar()` so the glass bar hides there too; each
  hider counts only while its own tab is selected (`laaTabBarScope`, BUS-360:
  a Work detail left the bar hidden after switching tabs). Before
  iOS 26 and with Reduce Transparency the capsules are opaque surface with a
  rule; Reduce Motion cross-fades instead of morphing. Chats, Plan (Today until 2026-12-06), Brain and
  Studio share one heading (LAA over a Georgia title) under a bare bar whose
  buttons are system glass; their search fields, filter chips and action
  buttons are standard glass (`Conduit/LAA/Design/LAAGlass.swift`), while rows, cards and note
  bodies stay opaque. A prominent button (`laaGlassButton(prominent:)`, the
  connect and primary actions on every tab) sets its own light label, so a
  screen's text colour never lands dark on its fill (2026-11-09: Work's and
  Doc's Connect read dark on teal). For the Conduit
  notifier only, LAA shows version and connection as read-only status and
  suppresses update prompts and actions in the shell, Settings and plugin
  catalog; the server decides updates. The Conduit finish-setup card is also
  hidden in LAA, with notification and voice settings still reachable in
  Settings. App-generated notices for unsupported server features describe
  them as unavailable without prompting for a notifier update; queued or
  unsaved data is still named.
  Other plugins retain their controls.
- The Mac Bridge is paired by a one-time code. The device token and its address
  are stored together in ThisDeviceOnly Keychain; TLS, network, revocation,
  scope and service failures are distinguished. Bridge tabs share the
  connection state and expose only their supported actions. Settings shows Mac
  connection status and opens the same pairing sheet even after a Keychain error.
  LAA Settings omits the old dashboard, server, setup and plugin controls. Its
  notification settings retain notification preferences and supported profile
  pairing, while hiding relay administration and the old shell commands; the
  appearance page omits controls for the upstream-only tab button and layout.
- Mac Catalyst uses the same compact one-column LAA shell and Bridge client.
  Its separate Hermes dashboard scanner accepts pasted codes or addresses,
  because the camera scanner is unavailable there. Watch, widgets, sharing,
  CarPlay, HealthKit and Live Activities are not included in the Mac build.
- The shared Bridge request supports JSON writes, idempotency keys, If-Match
  and per-request timeouts. It retains response metadata and structured HTTP
  errors; long-poll callers allow the wait plus ten seconds. Existing reads
  retain their original error mapping, and writes are never retried by the client.
- The standalone Usage screen opens from Work and lists AI before Storage. It reads the Bridge usage-proxy projection; quota windows, reset times, balances, credits and cost stay in their own units. Storage shows Mac mini and MacBook memory/SSD and the shared Google account quota. SSD free space below 80 GiB warns and below 40 GiB is critical; Google quota warns at 90% / 98%. The title row shows the last observation's age and a 今すぐ更新 glass button (arrow turning while a read runs) that refreshes the instant feed. There is no per-card refresh; the screen also supports pull-to-refresh and offers Retry if loading fails. The screen also refreshes while visible, at two-minute intervals, and on foreground activation. Failed reads keep historical values with their elapsed time; only never-observed values show 未取得. An explicit disconnect, a change of connection scope or denied access clears the observations. See `docs/laa/USAGE.md`.
- Since 2026-12-09 (owner): the active cards are AI Ultra, AI Ultra 2, AI Ultra (Others), AI Ultra 2 (Others) and Muse, then Storage, then the collapsed On Hold disclosure, which Claude Ultra now opens (Claude Ultra, ChatGPT (Pi), OpenCode, Claude API, Refuseless). Claude Ultra's card still reads 7d and Mythos there; the subscription stays in use through 2026-12-13. AI Ultra 2 (Others) is the second account's extras (`provider.google-ai-ultra2-others.<key>`, from the HQ benefits ledger's `peers.ultra2` through usage-meters), the same collapsible card with its own open state; since 2026-12-11 both AI Ultra (Others) and AI Ultra 2 (Others) open by default (`collapsedGroups` stores only explicitly closed groups) and unavailable rows carry an allowlisted `detail.reasonCode` rendered in Japanese (e.g. `flow_terms_pending`). Only AI Ultra's two accounts reach the widget. The rest of this ruling is the 2026-11-29 layout it replaced where they differ.
- AI Usage shows every service as an Orca-style card in one column, in this order (owner, 2026-11-29): Claude Ultra, AI Ultra, AI Ultra (Others), Muse, OpenCode, Magnific, Claude API, Refuseless; then Storage. There is no folded 「Others」 section. DeepSeek API and Liquid AI left the screen and the widget on 2026-11-29; Codex and GPT API left with GPT on 2026-11-28 (D-42), and a saved row of any of them never renders. The cards use a surface with 16 pt padding and radius, a 1 pt rule and a two-column grid (one column at accessibility sizes). Each window has a muted period, tabular value, square-ended 4 pt bar (caution below 25% remaining, critical below 10%) and reset below, if known; an unknown one reads 未取得 over an empty track, never 0%. AI Ultra (the Google group, Antigravity mark; no 「Gemini」 and no account name anywhere) shows the Ultra account's own 5h and 7d (`provider.google-ai-pro-ultra.quota`) once, at the top, whichever account the pool uses; its chevron opens Pro1, Pro2, Pro3 (pool accounts sub2, sub3, sub4, in that order) with their 5h / 7d and resets. The Ultra account is not listed a second time; Active (link colour) marks the account in use, in the header when it is Ultra. AI Ultra (Others) is collapsible: opened, the API development credit (left, expiry), the prepaid balance, this month's spend against the monthly cap (`spent / cap`, meter = what the cap has left), Flow, Flow Music, Colab and the subscription storage, each with its fetch time and 未取得 when the feed has none (`provider.google-ai-ultra-others.<key>`, from the HQ benefits ledger through usage-meters). Muse (2026-11-26) shows the account in use and opens to its three Free accounts' weekly allowance (no reset time; signed out is `auth_required`). OpenCode shows 5h, 7d and Monthly with resets. Magnific (AI credits against the grant), Claude API (credit left, expiry, fetch time, billing link) and Refuseless (balance, fetch time) are one-amount cards. Only Claude Ultra and AI Ultra reach the widget; Muse does not move Work's gauge.
- Claude's Fable weekly quota (`detail.fableWeekly`, `claude-weekly-scoped-fable`) is an optional, display-only window. It does not enter ordinary `windows`, the Claude headline, alerts, the Work weekly gauge or the widget's Claude 7d reading; ordinary consumers also ignore a `scoped` window or that ID. Missing, invalid or reset-expired Fable is unknown; a measured 0% remains 0%.
- Claude API shows its credit left, one row, and never its
  spend (GPT API left with GPT on 2026-11-28, D-42) (the owner, 2026-11-05; reaffirmed 2026-11-11 with "show the credit
  balance, a periodic reading is fine"). Neither provider publishes a balance
  API (checked 2026-11-11: Anthropic's Admin API and OpenAI's Costs API return
  spend only, and the dashboard billing routes need a browser session), so the
  reading is the billing page's balance recorded in HQ `catalog.verifiedMoney`,
  which usage-meters passes as `balance` and the Bridge as a `verified` item.
  The row shows that amount with its age, 請求画面の確認値 and the check time,
  and 残高なし in the attention colour at or below zero; without a reading it
  reads 未取得 with 自動取得できる残高がありません. Either way the note line
  opens the code-owned billing page (`platform.claude.com`). A cached `cost-month` from an older widget snapshot is
  neither drawn nor reused.
- nanoGPT is not listed (the owner cancelled it, 2026-11-11): the Bridge skips a
  `nanogpt` row the proxy still sends, and a saved row never renders.
- Never-observed values read 未取得 (not a dash) in the secondary weight.
- Proportional readings use the same thin Usage meter, and the meter follows
  its value: it grows to the reading when the row appears and slides to each
  new reading (Reduce Motion draws it in place). Its colour says whether the
  value needs a look: a quota window or a credit grant counts down and turns to
  the attention colour below a fifth left; storage counts up and turns past nine
  tenths used or at its warning level. Before 2026-11-11 every bar turned at
  90% filled, which painted a nearly full Magnific grant as a problem and an
  empty Codex week as fine. Magnific's bar is its AI credits left of the grant
  the feed names (`grantedAmount`, else `monthlyGrantedAmount`), with 付与 and
  the share left on the note line; a balance with no denominator draws no bar.
  A capacity warning tick overlays the track at the threshold.
- The shared segment control (Work, Today, Studio) puts the selected segment on
  `LAAColor.selectionFill` with a hairline edge and draws a hairline between two
  unselected neighbours, so where one segment ends and the next begins reads
  at a glance. The paper-white selected pill had vanished into the glass and
  Studio's two segments read as one word, "Works Drive" (the owner, 2026-11-11).
  The pill slides between segments unless Reduce Motion is on.
- Brain owner UI requests `audience=owner` on the Mac Bridge, requiring the
  server-granted opt-in `brain:owner` scope; an ordinary token cannot widen its
  area access by naming that audience. A denied device sees a localized Mac
  grant instruction. Owner search stays local and Bridge
  searches never re-rank with a model. Hidden paths and trash remain excluded.
- On iPhone, Brain opens the Mac Bridge when no security-scoped folder is selected;
  choosing the SyncTrain folder enables local, offline browsing. On Mac, Doc
  switches between separately bookmarked ~/Brain and ~/hq.
  It preserves the legacy bookmark and migrates a recognized selection without
  replacing a separately saved bookmark; it refuses the home folder. The local
  list shows folders (including empty ones) and Markdown notes. The user can
  browse, search, read and create folders or new notes with Markdown content.
  New notes journal their draft and use exclusive atomic creation, with an
  ignored staging fallback only when needed; an existing name is never replaced.
  The Mac Bridge remains a secondary source, with its opt-in `brain:create`
  scope and conflict-safe server naming. An uncertain Bridge create retains its
  exact request and key in ThisDeviceOnly Keychain for reconciliation.
- Doc's first page lists Daily Note, Brain, HQ and Inbox (owner, 2026-12-04).
  Inbox opens Brain's Inbox: Brain's Inbox folder in the folder holding both,
  the top-level Inbox when Brain itself, the Mac's ~/Brain or the Bridge listing is the root. With HQ
  chosen directly it asks for the containing folder like Brain; on Mac it switches
  to ~/Brain and opens Inbox. The Bridge's owner listing already includes Inbox;
  only non-owner listings keep it behind an explicit `area=inbox`.
- Doc opens local notes directly on editable paper and automatically saves settled
  changes after one second through the existing recovery journal and comparison.
  The title omits the extension; path and exact frontmatter stay in Information.
  A viewport-width text container wraps unbroken text; only tables scroll sideways.
  The keyboard format bar is one row and appears with the keyboard. Return continues
  lists or clears an empty item; checked text uses secondary ink. Session reading
  positions are scoped by vault and note. Home shows today's note, five recent
  notes, pins and folders; source and display choices live in the folder menu.
- Existing local notes can be edited with a pre-write recovery journal and
  digest comparison; a detected concurrent change keeps both versions for
  review. After exchange and fsync, the note is reopened and hashed before
  acknowledging success; a newer external save retains the draft and pending
  recovery. Recovered conflicting drafts enter the journal before choices appear,
  and a missing or renamed note still offers its retained draft for export.
  The journal reserves 30 ordinary versions and at most 128 MiB per note; unique
  conflict, displaced and interrupted versions are never automatically evicted. If those
  versions fill the limit, the pending stage remains available for export.
  The local vault appends `.laa-tmp` to its device-local `.stignore` on connect
  unless its final `*` indicates SyncTrain selective sync, which it leaves intact;
  new-note staging requires that rule to pass a conservative local check;
  SyncTrain applying it still needs device verification. Existing notes require
  atomic exchange; unsupported providers retain the draft for export and leave
  the original unchanged. The temp folder is created only if fallback is needed.
- The App Shortcut “今日のデイリーノートを開く” opens
  `Brain/daily journal/YYYY-MM/YYYY-MM-DD.md` inside the selected folder's
  Brain vault, or `daily journal/YYYY-MM/YYYY-MM-DD.md` when the selected
  folder is the Brain vault itself (no Brain child), for editing. It creates
  the month folder and an empty note exclusively if absent, never replaces an
  existing note, and refuses a linked Brain instead of writing a second daily
  folder at the selected root. A pending request waits for local folder access
  and for any open editor to close. If no folder is selected on iPhone, it
  offers the local folder picker instead of Doc's usual Mac connection screen.
  On Mac it first selects the saved Brain bookmark; if unavailable, it prompts
  for Brain and never writes into HQ.
- Assets Drive uses the paired `media:read` Bridge and Google Drive API for My Drive,
  shared drives, shared items, recent, starred, full-text search, folders, paging and
  bounded thumbnails. Protected local metadata appears before refresh. Images,
  PDFs, Office files (Quick Look), exported Google documents and audio/video have
  previews. Existing Range playback, PiP/AirPlay controls, version-scoped resume,
  offline copies and sharing remain in use. Google Drive web links and
  `hortensia://drive` / `laa://drive` / `laa://assets` links resolve inside this
  Drive browser to their folder or file, with Workspace falling back to Ultra
  when the item is absent. Photos/files upload through bounded
  resumable chunks and opt-in `media:write`; no device receives write access by
  default. A lost chunk or final response queries Google’s received offset before
  resuming; completion is retained until the one-hour session expiry. Closing the
  upload view or restarting Bridge does not preserve the session.
  Google consent is an operator prerequisite.
- Assets Studio lists works and requests, preserves unsent or uncertain drafts,
  and supports typed approvals and stopping through the scoped Bridge. Studio
  remains the executor; media and Drive delivery are linked from the work.
  Unsupported approvals require the Mac, and terminal requests can be submitted
  anew against the current work revision. A busy creation keeps the same ID,
  body and key for an explicit retry. With Studio contract v2, the work board
  adds search, media filters, versions and target-specific review history;
  uncertain reviews retain their UUID and body for an explicit retry. Library
  shows principles, reference materials and reusable request text. PDF and
  USDZ previews use iOS components. Video and audio call the shared Drive player
  through one Studio adapter; its shared transport retains both the Drive
  version check and Studio's optional timeout.
  The v2 app screens, real intake and iPhone playback remain to be verified.
- Atelier (owner, 2026-12-04): while a piece is sending, awaiting its receipt
  check or in production, the stage shows only the waiting canvas, never the
  previous piece (iPhone hero; on a Mac, the auto-selected latest piece);
  earlier pieces stay in Recent. Every Start guard is one
  `LAAAtelierStartBlocker` case, and the composer shows its Japanese reason
  beside the disabled Start; a piece in production blocks the next Start, and
  the receipt's duplicate-submission guard is unchanged. Capsules, Start,
  option chips and picker-sheet rows use Chat's press style
  (`LAATactilePressButtonStyle`: 0.94×, 0.82 opacity, 0.08 s, 0.45 disabled).
- The Studio tab holds Studio and Drive as its two pages under one Studio
  heading, switched by a Studio | Drive pill bar in the Work hub's style. It
  opens on Studio, and a Drive link (`laa://assets`, `laa://drive`,
  `hortensia://drive` or a Google Drive web address) opens it on Drive. The
  former Drive card that pushed a second screen and the disabled Inspiration
  chip are gone; the Mac keeps Studio and Drive as two sidebar sections (the
  owner, 2026-11-09).
- Brain keeps Recent, Tags, conflict copies and an image-note Gallery as
  secondary local views; its Bridge source retains Recent and Folders.
  The Gallery reuses the note attachment resolver and shows one cover per
  image-bearing note; the note itself shows all embedded images.
- Local note management renames or moves without rewriting Markdown, using
  coordinated exclusive rename, source-digest checks and pre-move recovery
  history. An existing destination is never replaced. Trash moves to a unique
  name in `.trash`, with original-path recovery history. A changed source stops
  the action and retains both versions. Relative links and inbound links are
  preserved verbatim, and the sheet explains they are not automatically updated.
  The destination picker and the new-note sheet name the chosen folder (Brain,
  HQ, or the folder picked on the phone) rather than always Brain (2026-11-09).
- The Doc tab (internal name `brain`, the vault keeps its folder) edits the
  note's own Markdown with the formatted reading in place: heading marks and
  list markers are hidden and drawn as glyphs, inline markers stay visible only
  on the caret's line, and a table is a real editable grid. The format bar in
  Liquid Glass changes the block under the caret (headings, bullet, numbered,
  checkbox, quote, bold, italic, strike, code, table). Nothing is converted to
  a private document model: an untouched block is written back byte for byte,
  and a note that ends on a table row gets an empty text run after it (so the
  caret and the format bar have somewhere to go) which adds no bytes while it
  stays empty,
  and syntax the editor does not render (frontmatter, `:::`, `%%`, HTML,
  footnote definitions, pipes inside code fences) is preserved. Styling is
  applied only to attributes and never while an IME composition is open, so
  Japanese input, selection and undo stay the system's. Covered by
  `ConduitTests/LAAMarkdownEditorTests.swift` (round trip, one-cell edits with
  extra cells/empty rows/emoji/escapes, fenced pipes, block toggles, Return
  continuation, the IME gate).
- The editor's caret is as tall as the font being typed (ascender to
  descender) and sits on the line's TextKit 2 baseline, not the 1.7× line box,
  on iPhone and Mac; hidden Markdown markers never size it, an empty list item
  or heading keeps its text's row height instead of collapsing onto the row
  above, a blank line (shorter than the font) keeps the system's caret, and
  revealing the caret, selection and margin glyphs keep the system's line box (2026-11-12,
  `ConduitTests/LAAMarkdownInteractionTests.swift`).
- Editing keeps the latest unsaved buffer and its base in protected app-private
  storage after a 400 ms typing pause and when the app leaves the foreground.
  Reopening offers that buffer, or both versions if the vault changed. Successful
  saves clear the buffer. The creation menu also opens today's daily note.
  Presenter refreshes retain the current list while fetching the next listing.
- Settings opens from the gear. New chat and voice remain reachable from the
  Chats list; the App Store build keeps its existing shell.
- Every tab's bar carries the same gear in the same place, with the same
  accessibility identifier; the Chats screen keeps its own "Chats" heading and
  an empty navigation title. The gear's frame is compared across tabs, so the
  UI checks run on the 440 × 956 `LAA 16 Pro Max` simulator and no longer
  assert a device size. `LAAChromeUITests` and the other `LAA_BUILD` checks
  are not in GitHub CI (its smoke job generates `project-tests.yml`, which does
  not define `LAA_BUILD`): run them locally with
  `xcodegen generate --spec project-laa.yml` and
  `xcodebuild test -scheme Conduit -destination 'platform=iOS Simulator,id=DFFD3966-F54E-4C7A-A161-59201C7EA105'`.

**Open gaps**
- Screen-specific v2 restyling and action labels belong to their screen tasks.
  Some existing filled buttons use the link color and white text, which does
  not have sufficient contrast in dark mode; their screen tasks should use the
  semantic filled-button color pair. The existing Hermes login retains its
  Conduit backdrop.
- Work routines remain unavailable. Drive's iOS build,
  simulator UI, PiP, AirPlay with the authenticated resource loader, fullscreen
  rotation, audio interruptions, macOS permission and real Drive device behavior
  still need their respective tests. File attributes do not guarantee an atomic
  revision within a single chunk.
  Brain's Bridge source cannot edit existing notes; relative images there are
  shown as references until Bridge supports them.
  The Mac Syncthing and Git ignore rules must be installed before using local editing with SyncTrain.
  On the actual iPhone, verify SyncTrain full-sync/send-receive mode, the folder
  picker, bookmark persistence, creation and synchronization in both directions,
  and whether the provider supports exclusive rename and atomic exchange.
  Ordinary checked replacement is disabled because of its comparison-to-rename
  race. Even exchange cannot retain writes made through an old file descriptor after its displaced
  contents were captured. Mac-local overwrites are outside this app's protection;
  vault-git-sync records the Mac vault periodically.
  Cold-open latency under one second has not been measured on the actual
  SyncTrain provider; first listing and indexing depend on vault size and access.
  Folder renaming, automatic inbound/relative link rewriting and Obsidian
  plugin-specific behavior are not implemented.
  Local recovery history is keyed by vault path, so moving or renaming the vault
  hides its earlier records until the original location is selected again.
  The LAA shell uses
  a single-column chat even on a wide iPad window; upstream Bots and Tasks tabs
  are not in this five-tab shell.
- Hermes reports a zero billed cost both for a true zero and a missing billed
  cost, so the Usage tab labels that actual cost unknown rather than guessing.
- Project version errors provide the current ETag in the 412 error details;
  callers must read the resource again if an error has no current ETag.
- LAA Catalyst hides location settings and does not start background location sharing because its sandbox has no location entitlement. Other builds keep their existing behavior.
- In the LAA Catalyst notification extension, a Keychain read error logs its status without logging key material; an unavailable App Group container is logged once per extension process. The owner confirmed that the signed app and extension profiles allow the existing App Group identifiers; end-to-end decryption and push delivery still require a signed Mac check.
- A preliminary Developer ID archive, export, app and DMG notarization and Gatekeeper check succeeded. The owner will repeat signed distribution after review; local ad-hoc tests do not establish push or App Group access.

**Checked:** 2026-12-11, laa/tabbar-badge-anchor-20261211 (Work tab badge covered the 24 pt Work icon on every iPhone 16 Pro Max root screen in build 2612102035 because `LAAGlassTabBar.badge` wrapped `.alignmentGuide` inside an `if count > 0` Optional and placed `.accessibilityHidden(true)` after it; removed the Optional wrapper and placed both guides outermost; `GlassTabBarTests.tabBarBadgeSitsClearOfIconCenter` & `badgeFitsInsideTabCapsuleWithoutClipping` rendered at 440 pt dark/light; `swift test` in `Vendor/LAAKit/` 53/53 + `kit-check` + `laa-app-gate pre hortensia`); 2026-12-11, laa/doc-back-title-20261211 (Doc back pill read "…" on the owner's iPhone 16 Pro Max in build 2612102035, captured with `laa-phone`; label fixed to its own width with `LAABrainHierarchy.backLabel`, `LAABrainTests.testBackTitlesRoutePathsPinsAndRouteUpdates`; generic iOS Release via `laa-app-gate pre`); 2026-12-10, laa/connect-prompt-20261210 (Doc, Drive and Astrantia use `LAABridgeConnectPrompt`: Astrantia no longer tells a revoked or unauthorized device to just connect, Doc and Drive offer a Keychain re-read instead of a dead end, one `Connect to Mac` label; `LAADesignTokensTests.testBridgeConnectPromptFollowsTheLinkStatus`; iOS/Catalyst Release via `laa-app-gate pre`); 2026-12-09, laa/venice-app-text-20261209 (the retired provider removed from Usage text and the usage/view/widget test fixtures; the Studio v2 client fixture names its refused engine `unsafe-fixture`; check-feature-map, l10n coverage and plan-tests validate; Swift files parse-checked, tests not run: no iOS Simulator on the Mac mini); 2026-12-09, laa/usage-ultra2-onhold-20261209 (Claude Ultra to On Hold, AI Ultra 2 (Others) card after AI Ultra (Others), Work's gauge from the active quotas with AI Ultra as one pool; `LAAUsageV2ModelTests`, `LAAUsageV2SnapshotTests`, `LAAUsageViewSnapshotTests`, `LAAUsageWidgetTests` through laa-sim on the 440×956 simulator; Bridge suite); 2026-12-04, laa/doc-inbox-initial-20261204 (Doc's first page adds an Inbox row beside Daily Note, Brain and HQ; `LAABrainHierarchy.inboxDestination`, `testInboxRowDestinationForEveryRoot`, `testInitialViewShowsInboxAndOpensItsNote`; real vault owner listing read through the Bridge route: 167 Inbox notes listed and one read); 2026-12-04, feat/atelier-gen-ui-button-fix-20261204 (Atelier hides the previous piece while generating, named Start blockers with Japanese reasons, Chat press style on capsules/Start/sheets; `LAAStudioTests` added, iOS/Catalyst Release builds via `laa-app-gate pre`); 2026-11-29, laa/drive-deeplink-20261129 (Drive deep links parse and resolve in app, folder breadcrumbs and file preview, Workspace→Ultra fallback, bridge parents metadata; Bridge suite, scripts unittest, iOS test build and weak-date binary check; unit execution not run here); 2026-11-29, laa/usage-1129 (all services as cards, AI Ultra with Pro1–3, AI Ultra (Others), DeepSeek API, Liquid AI and the retired balance-only card removed; `LAAUsageV2ModelTests`, `LAAUsageV2SnapshotTests`, Mac Usage shots narrow and wide); 2026-11-28, master at 0329bc9bc (Usage retirement of Codex and GPT API, D-42, from ee397f60f and 37a132466: Rulings only; `LAAUsageV2ModelTests` and the Bridge usage tests as those commits left them, not re-run here); 2026-11-28, master (LAA Kit 0.6.0 vendored; the glass bar's hide registry scoped per tab, `LAADesignTokensTests` `testTabBarHidersOnlyHideTheirOwnTab`; parse-checked only, not built here); 2026-11-27, laa/v2-design-polish (Usage provider cards carry monochrome line icons with no disc; Doc search placeholder Search and Retry in accent); 2026-11-27, laa/muse-freshness (Muse readings up to 24h old while usage-meters vouches in freshUntil: Bridge usage-sources); 2026-11-26, a7648be3 (Wave 2 shell and Appearance code paths); 2026-11-26, laa/duet (Muse card: Bridge usage-sources, `LAAUsageV2ModelTests`, `LAAUsageV2SnapshotTests` with Muse open in light and dark); 2026-11-25, laa/v2-chat (Usage cards, active Google account and separate Fable window from laa/v2-usage; source and model/snapshot test coverage); 2026-11-24, laa/lab-uifix (BUS-504: iPhone Daily Note without a local folder; Doc's ordinary launch and Mac's bookmarked Brain selection unchanged); 2026-11-23, laa/gemini-models (Google AI Pro's group on Usage: bridge usage-sources and the whole Bridge suite, `LAAUsageViewSnapshotTests` closed and open in light and dark); 2026-11-12, worktree-agent-ac6fa60a137e71af2 (Doc editor caret sized to the typing font on the line baseline); 2026-11-11, worktree-agent-a84bbfed81904bb50 (Usage's 今すぐ更新 button restored beside the age); 2026-11-11, worktree-agent-a582bebf107764004 (nanoGPT removed from the Bridge list, the app and the widget; API credit rows from the billing-page reading with 未取得 and the billing link; meters that follow their value and colour by direction; the segment control's selection and dividers; checks in the commit message); 2026-11-11, laa/s2-sys (shared v3 controls and Japanese settings; Swift syntax and 46 branding tests pass; simulator/Catalyst execution pending because the external build SSD disappeared); 2026-11-09, laa/app-polish-1109 on fdd24c03 (Studio | Drive pages, one Usage meter, light labels on prominent buttons; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-11-08, based on c06b0513 (Usage capacity model, shared feed and snapshots; physical iPhone pending); 2026-11-06, laa/doc-editor (Doc tab name and the Markdown-native editor); 2026-11-02, laa/fixes (live freshness, failed widget fetches, service links, login company icon); laa/brain (local note management, Gallery, draft retention and Bridge fallback); laa/glass (shared tab heading and glass controls); 2026-11-02, based on 6224e0bd (Google API Drive, metadata cache, Office previews and uploads).; 2026-10-31, BUS-322 (Catalyst app; distribution verification pending); 2026-10-31, laa/usage-widget (Usage state, UI and hosted screen snapshots); laa/v2-shell (design v2 common shell); laa/v2-brain-assets (Brain and Assets); f58f5896 (Brain); 3ab4a362 (general Bridge requests)

## LAA Work tab

The LAA build's Work hub contains the owner's Linear tasks, sessions and projects, each with the short number the owner says in chat (`T12` task, `S4` session, `P2` project). Routines (`R7`) and skills (`K3`) are listed with their numbers only in Alstroemeria › Digital (one home per feature, 2026-12-10; HQ HARNESS「アプリ間の表示の置き場」). AI usage is opened from Settings.

Short numbers (refs) give each task, session, project, routine and skill a spoken alias (`T12`, `S5`, `P3`, `R2`, `K7`). The Bridge owns the registry, decorates list and detail responses with `ref` and resolves `GET /v1/refs/{ref}`; the `laa-bridge ref`/`refs` CLI reads the same file while the server is down. Ref display, VoiceOver and search in the app are a separate LAA app task. Scheduled runs (the `laa-cron` label HQ's paseo_job.py puts on each run) and the agents they start stay out of the session lists, short numbers and notices, while the jobs themselves run on (owner, 2026-11-09); `scope=all` and `requestId` still read them.

A session's heading is the bar's own: the name on the employee chat's small glass, with the short number and the phase under it, and the transcript has no heading card (a request/observation mismatch stands at its top instead). Mac uses its window title rather than a second pill. Opening a conversation lands on its end without a scroll: the remembered copy places the page before the Mac answers, growth (a late picture, a measured lazy row) is followed until the owner drags, and a waiting decision stays where it was moved. Tool calls are not part of the transcript, so no `実行 N件` row is drawn. The follow-up field is one 36pt row under the text — picture, model · effort, Fast, stop while a turn runs, Send — and only the model name truncates; Work offers no dictation. Fast is shown only when the daemon reports a value, pressable only when the Bridge advertises `capabilities.fast`, and read-only otherwise; a failed observation keeps the last value with `最終確認`.

Pictures added to a follow-up go up as JPEG of at most 900 000 bytes with the longest side at most 1600 px: they are rendered at scale 1 (a renderer at the screen's scale made an iPhone screenshot three times that size, and it was refused) and step down in quality (0.7, 0.55, 0.4), then size (1280, 1024, 800 px), until they fit; four fit the Bridge's 4 MiB image budget. The owner is asked to shrink a picture only when even the last step does not fit (2026-12-09).

A parent session's children stay folded under it until opened; a folded child waiting for a decision shows on the parent. Archiving a session archives its children and reaches Paseo, along with a workspace left empty (never a worktree, which would delete files); a tree with a running or undecided agent is refused, and restoring brings back only the chosen row. Projects archive and restore on the Bridge only, and their sessions stay as they are.

On the Mac (Catalyst only; the phone keeps one session per screen), Work › Sessions shows the session list beside one or more panes, split side by side or stacked (the owner, 2026-11-11: Ghostty's splits with Orca's per-agent panes). Each pane is its own session — its own scroll, follow-up field, model controls and live observation — under a heading with the pane number, the model's face, the name and short number, and the phase · model · effort; the focused pane carries the link colour on that heading, and the others sit under a light veil. A list row opens in the focused pane; a session already in a pane focuses that pane instead of opening twice. The row menu opens beside or below; dragging a row or a pane's heading onto a pane's edge splits there, onto its centre replaces it (two panes trade places). Dividers drag with a minimum pane size and a double click halves them. The Pane menu holds Ghostty's keys: ⌘D right, ⇧⌘D down, ⌘] and ⌘[ next and previous, ⌥⌘ and an arrow by direction, ⇧⌘↩ zoom, ⌃⌘= equal sizes, ⇧⌘W close (⌘W and ⌥⌘W stay the window's Close and Close All). At most six panes; a zoomed pane is drawn alone and the others are not built, so their observations stop until it is restored. The layout is saved per window and a pane whose session is gone empties.

**Siblings:** Bridge pairing · the shared IME-safe composer and durable draft
store · the session and project API · the owner-task API · Console job observations

**Code**
- Work UI and request journal: `Conduit/LAA/Today/LAAWorkHub.swift`, `Conduit/LAA/Work/LAAWorkViewModifiers.swift`, `Conduit/LAA/Staff/StaffAvatarView.swift` (`LAAStaffStill`), (Task UI removed on 2026-12-17 and migrated to the standalone Freesia `laa-notes` app; task links forward to `laanotes://tasks` via `LAANotesHandoff` in `Conduit/LAA/Search/LAASearchRouter.swift`),
  `Conduit/LAA/Work/LAAWorkRef.swift` (short numbers, label and the one search rule),
  `Conduit/LAA/Work/LAAWorkListPicker.swift` (the list pulldown Sessions and Tasks start with),
  `Conduit/LAA/Work/LAAWorkStatusMark.swift` (done, error, waiting and running marks for sessions and routines),
  `Conduit/LAA/Work/LAAWorkSessionDetail.swift`, `Conduit/LAA/Work/LAAWorkComposer.swift`,
  `Conduit/LAA/Work/LAAWorkMessageForm.swift`, `Conduit/LAA/Work/LAAWorkSessionControls.swift`,
  `Conduit/LAA/Work/LAAWorkCopy.swift`, `Conduit/LAA/Work/LAAWorkSectionSelector.swift`
- Usage meters and refresh: `Conduit/LAA/Usage/LAAUsageView.swift`, `Conduit/LAA/Usage/LAAUsageCards.swift`, `Shared/Widgets/LAAUsageReading.swift`, `Shared/Widgets/LAAWidgetUsageBuilder.swift`, `ConduitWidgets/LAA/LAAEmployeeWidgetViews.swift`, `bridge/src/routes/index.mjs`, `bridge/src/routes/usage.mjs`, `bridge/src/usage/capacity.mjs`, `bridge/src/usage/routine.mjs`, `docs/laa/USAGE.md`; tests: `ConduitTests/LAAUsage/LAAUsageBarRenderingTests.swift`, `ConduitUITests/LAALabCaptureUITests.swift`, `bridge/test/capacity.test.mjs`, `bridge/test/usage-routine.test.mjs`
- Mac Catalyst list/detail columns: `Conduit/LAA/Mac/LAADesktopLayout.swift`,
  `Conduit/LAA/Work/LAAWorkDesktop.swift`,
  `Conduit/LAA/Today/LAAWorkHub.swift`; tests: `ConduitTests/LAAWorkDesktopTests.swift`,
  `ConduitUITests/LAAWorkDesktopUITests.swift`
- Mac Catalyst split session panes: `Conduit/LAA/Work/LAAWorkPanes.swift` (the layout tree, frames,
  dividers, focus and drop regions), `Conduit/LAA/Work/LAAWorkPaneViews.swift` (the pane area, heading,
  drag and drop, the Pane menu), `Conduit/LAA/Mac/LAAMacCommands.swift`; tests:
  `ConduitTests/LAAWorkPaneLayoutTests.swift`
- Legacy local owner tasks: iOS/Mac UI removed on 2026-12-17 (open rows previously migrated to Linear `BUS` and retired in Freesia `laa-notes`); Bridge endpoints remain intact for backend/agent compatibility.
- LAA composer formatting and instruction-file editor: `Conduit/LAA/Instructions/`; keyboard menu inserts Markdown at the selection and preview renders it. Instruction editing is disabled in both app and Bridge pending independent review. It uses dedicated scopes, conditional saves and backups; external non-cooperating writers retain a check-to-rename race.
- Composer primitives: `Conduit/Views/Components/ComposerPasteTextView.swift`,
  `Conduit/Views/Components/ComposerFullEditor.swift`, `Conduit/Views/Components/ComposerDraftStore.swift`
- Bridge contracts: `bridge/README.md`, `docs/laa/BRIDGE.md`
- Linear owner endpoints and catalog: `bridge/src/tasks/linear-owner.mjs`, `bridge/src/routes/linear-owner-tasks.mjs`, `bridge/src/routes/skills.mjs`, `bridge/src/routes/skill-metadata.mjs`, `bridge/src/routes/routines.mjs`, `bridge/test/linear-owner-tasks.test.mjs`, `bridge/test/skills.test.mjs`, `bridge/test/routines.test.mjs`
- Scheduled runs kept out of Work: `bridge/src/sessions/service.mjs` (`routineAgents`), `bridge/test/sessions-routine.test.mjs`
- Short numbers (refs): `bridge/src/refs/registry.mjs`, `bridge/src/refs/service.mjs`, `bridge/src/refs/items.mjs`, `bridge/src/refs/routes.mjs`, `bridge/src/refs/cli.mjs`, `bridge/src/refs/present.mjs`, `bridge/test/refs.test.mjs`; contract: `bridge/README.md`, `docs/laa/BRIDGE.md` §9
  List cache and latency regressions: `bridge/src/tasks/list-cache.mjs`,
  `bridge/test/linear-list-cache.test.mjs`, `bridge/test/linear-owner-performance.test.mjs`.
- Tests: `ConduitTests/LAAWorkTests.swift`, `ConduitTests/LAAWorkRefTests.swift`,
  `ConduitUITests/LAAWorkUITests.swift`, `ConduitUITests/LAAWorkSessionUITests.swift`, `ConduitUITests/LAATaskRunUITests.swift`,
  `ConduitUITests/LAAWorkRefUITests.swift`, `ConduitUITests/LAAWorkShotsUITests.swift`, `scripts/laa/work-ui-fixture.mjs`

- Full Linear client: in-app Task UI moved to standalone `laa-notes` (Freesia) on 2026-12-17; contract: `bridge/docs/personal-tasks.md`.
  Bridge (preserved for Freesia and agents): `bridge/src/tasks/personal.mjs`, `bridge/src/tasks/agent-inbox.mjs`,
  `bridge/src/tasks/owner-notifications.mjs`, `bridge/src/tasks/operation-ledger.mjs`,
  `bridge/src/routes/personal-tasks.mjs`. Tests: `bridge/test/agent-inbox.test.mjs`, `bridge/test/linear-actor.test.mjs`.

**Rulings**
- Work uses a three-destination selector (`Projects`, `Sessions`, `Decisions`; `Tasks` moved to Freesia and task deep links forward to `laanotes://tasks`) and keeps New available while a session is open. Usage and its widget share kit meter semantics; the Bridge refreshes MacBook capacity and API balances at 05:00 JST, separately from interactive Sync.
- Session and successor writes keep the exact body, request ID and idempotency
  key until their outcome is known; the existing composer never sends through
  Hermes for these requests. Event history gaps trigger a detail and artifact
  reread. The row shows the model with an unverified marker where needed;
  mismatches remain visible.
- Closing the full-screen composer refreshes the inline editor immediately.
  If a created workspace's actual branch differs from the requested name,
  show both names and the actual branch in the session confirmation.
- Project instruction edits require a readable body and If-Match. A 412 keeps
  both the user's edit and the current version for an explicit choice. A name
  change alone does not replace shared instructions. Legacy references are
  shown as unapplied metadata and can only be explicitly cleared.
- Tasks reads only the owner's undelegated Linear issues in team
  BUS (LAA); there is no separate Priority tab. Creation assigns LAA in Todo. Confirmed swipe deletion uses Linear issueArchive, preserving
  the assignee and state; the toolbar archive list restores with issueUnarchive.
  Trashed issues are excluded even with includeArchived. Edits and archive writes carry `If-Match: updatedAt`; this is a read/check,
  not an atomic Linear compare-and-swap. The exact UUID, body, version and
  idempotency key remain on device while a result is uncertain. Legacy local
  owner-task data is retained without automatic migration.
  Healthy in-flight writes show progress. A readback can clear an uncertain
  request only when its requested fields or archive state are reflected.
- A task may carry the Bridge's execution record (`run`): the assignee (社長 or
  a staff member), the profile it started with, a state (queued, running,
  awaiting_decision, done, stopped, failed), the session and a short report.
  The row's second line reads 担当 then the contract's Japanese status
  (取得待ち / 実施中（S5） / 判断待（S5） / 完了（S5） / 停止（S5） /
  取得できません) beside priority and due date; 判断待, 停止 and 取得できません
  use the attention colour, 完了 the link colour, and a status with a session
  opens `laa://work/sessions/<id>`. A missing `run` (an older Bridge, or a task
  an agent registered) reads as 担当 社長 with no badge, as before.
- The list's controls are one line (owner, 2026-11-14; text controls with
  no capsule since 2026-11-27): two toggles, Created (`run != nil`) and
  Assigned (`run == null` or the owner's own run), then, beside the grouping
  menu, one menu showing what is on screen with its count (All 12). 自分に関係 is gone: neither toggle
  lit is the old default (every task the Bridge returns, created or
  assigned), at most one is lit, tapping the lit one turns it off and
  tapping the other moves the light, like the quick filters. The range is
  kept on the device (`laa.work.taskFilter`, the same raw values, so a saved
  range carries over). The count menu holds すべて and the quick filters
  with their counts and, under a divider, アーカイブ; the archive is not
  kept, hides the toggles (it is not cut by the range), and creating a task
  leaves it. On a column too narrow for the line the まとめ方 menu keeps only
  its icon. The archive's rows come back
  by swipe on the phone and the row menu on the Mac, whose column uses the
  same controls. 受信箱 and すべての課題 are no longer in it: they pushed other
  screens and read as unrelated to the list (owner, 2026-11-11). Sessions'
  pulldown has the same form: 新しい順, プロジェクト別, アーカイブ, then
  プロジェクトを管理. While a staff member's task is still queued, running or waiting for a
  decision, the visible list re-reads every 15 seconds; another section or the
  background stops it, and an all-owner list is not polled.
- Creation offers 担当 (社長, or Monet [default], Argus, Morgan, Shannon,
  Euler, Talos and Ada from `LAAStaff`) and, for staff, the model and the
  effort as the shared two capsules (`LAAModelEffortPickers`; the model menu
  lists the table's models, the effort menu that model's efforts, and another
  model keeps the effort, else High, else the nearest; owner, 2026-11-12),
  still sent as one profile from `/v1/session-options` (default `defaultProfile`), with
  「Monetが取得して、完了まで進めます。」under it. The POST carries
  `assignee` (`{kind: owner}` or `{kind: staff, staff}`) and, for staff,
  `profile`; the same fields are part of the mutation allow-list and a
  readback matches them against `run`. Editing shows 担当 and モデル read-only.
- 完了 is a second trailing swipe action (アーカイブの削除 stays), the row menu,
  the list's batch button for picked rows (below), and a small 完了にする glass
  capsule beside the number in the detail's header, at the size of the list's
  capsules (owner, 2026-11-12: the old full-width bordered button in the 実行
  card was 「ダサい・でかい」); the 実行 card keeps the running reason and a
  failed completion reads under the title. A confirmation names the list removal, the HQ record
  and, when a session exists, that it is archived. It posts
  `/v1/linear-owner-tasks/<id>/complete` with `If-Match: updatedAt` and the
  existing protected draft/idempotency path; a running task is disabled with
  「実施中のため、終わってから完了できます」, 409 `session_running` reads
  「実施中のため完了できません」, and a success removes the row at once.
- Work › Tasks on the iPhone starts with the filter row (作成/担当, the 表示 menu with counts and アーカイブ, まとめ方) right under Work's section picker. The heading band (`TASKS`/`ARCHIVE`, タスク, N件; id `work.tasks.total`) was removed (owner board decision 2026-12-06 「Work›Tasksで不要な箇所: 見出し帯（TASKS／タスク／件数）を消す」); the 表示 menu's label and counts say when the archive is shown and how many rows there are. The Mac list (`work.desktop.tasks`) never had that heading and is unchanged.
- The task list is cut into folding sections (owner, 2026-11-11: 「タスクが
  めちゃくちゃ見にくい」「ジャンル別に分けて表示」). The default is ジャンル:
  Linear's project, then its first label, then the title's 【…】 or 「X：」
  prefix, then the earliest word in the title (security, company and trading
  words win wherever they stand) give LAAアプリ・AI・道具・セキュリティ・
  Mac・環境・トレード・会社・法人化・制作・発信・学び・暮らし, その他 last (the app genre's words include Campanula beside the old name LAA Voice, 2026-12-06); an
  unknown project or label becomes its own section. A row in its genre's
  section drops a prefix that only repeats the genre (「LAAアプリ：」,
  「【法人化】」). The まとめ方 menu also offers 期限 (期限切れ・今日・明日・
  7日以内・それ以降・期限なし), 担当 (社長 first, then staff in `LAAStaff` order
  with the mascot) and 優先度, plus すべて畳む／開く; the grouping and the folded
  sections are kept on the device (`laa.work.taskGrouping`,
  `laa.work.taskFolded`). The count menu beside it narrows the list to 期限が近い
  (due within three days or overdue), 要対応 (判断待・停止・取得できません or
  overdue) and AIが担当, each with its count; one with nothing in it is not
  offered, the menu's label and count follow the choice, and the choice is not
  kept. These were a second line of chips until 2026-11-14, which pushed the
  rows down. Inside a section rows keep the list order (priority, due,
  updated).
- A row is a select box, the number, the title and one quiet meta line with only
  what is set: the genre dot (when not grouped by genre), the staff mascot
  and name, the status capsule (a link to its session), the due word (今日・
  明日・weekday・date, plum when overdue or today) and Linear's priority bars.
  The owner's own task with nothing set is one line. The box only picks
  (owner, 2026-11-12, after a tap on the old completing circle finished two
  tasks by mistake; replaces 2026-11-11's circle with its 1.4 s hold): several
  rows can be picked, a picked row shows a filled box and the selection fill,
  and nothing is written to Linear. While anything is picked, a bar under the
  controls shows 「N件を選択中」, a clear button and 「選択した
  N件を完了にする」; it sends the same protected completion for each picked row
  in screen order, one at a time. Each confirmed row leaves at once; a refused
  one stays on screen and picked with its reason; an unknown outcome stops the
  batch there, keeping its request on the device for the retry and the rest
  picked. When a picked task has a session, one confirmation names them all
  (「選択した3件を完了にしますか？」, セッション（S5・S8）はアーカイブします).
  Only rows on screen stay picked: a filter, a search, a fold or the archive
  drops the rest. A running task's box is dashed and refuses with
  「実施中のため、終わってから完了できます」 as a self-clearing note. No key
  picks or completes (on the Mac the list opens with its first row selected);
  Esc clears the picks. A tap on the row opens the detail (phone sheet, Mac column);
  editing is the row menu, the leading swipe and the detail's 編集. The detail
  shows Linear's properties as icon, label and value, only those that are set,
  under the number, the genre chip and the title.
- Performance: the sections are a value (`LAATaskBoard`) rebuilt only when the
  tasks, range, chip, search, grouping or day change; rows are equatable views
  carrying precomputed text, the Mac's hover lives in the row, a refresh that
  returns the same tasks assigns nothing, and the snapshot is encoded and
  written off the main thread only when the tasks changed.
- Routines expose schedule, destination and current state separately from the
  last run, business result and notification result. Missing observations stay
  unknown. On the phone the scheduled routines form one day tree: a rail down
  the left, a tan point for each part of the day (朝 5–11時, 昼 11–17時, 夜
  17–24時, 深夜 0–5時, then 時刻未確認) and one node per routine, ordered by
  its clock (the next run, else the first HH:MM in its schedule). The node is
  the last result's mark, an error also says エラー in red, and a tap opens the
  details on the rail. The Mac column groups and orders its rows the same way
  with the same marks. Neither says 「最新ではない可能性があります」 for an old
  `fetchedAt` any more (owner, 2026-11-11); a read that fails still says so.
- 「停止中（n）」 holds every routine whose `state` is `paused`, whatever its
  trigger (a timed one too), folded under the day and closed at first, on the
  phone and the Mac alike (owner, 2026-11-23; it replaces 「常駐・手動・時刻未確認」).
  A resident, manual or unknown-trigger routine that is not paused ends the
  day on its own 「常時」 band, by name and without a clock. Search reaches
  both; the toggle keeps `work.routines.services` and reads 開いています /
  閉じています; with nothing paused it is not shown (`LAAWorkRoutineShelf`).
- Session and routine marks: a filled teal check is 完了, a filled red mark is
  エラー (also 停止未確認), a filled plum mark is 判断待ち, a pulsing teal dot
  is running, and hollow rings are no result, stopped or paused. The session
  detail's phase uses the same colours. Structured triggerKind separates scheduled jobs from folded services,
  manual jobs and unknown triggers (legacy launchd observations stay folded).
  Skills are grouped with Japanese summary/detail metadata; unregistered names
  keep their original description under Other. SKILL.md bodies are never sent.
  Skills do not execute from this list.
- A short number is shown, when the Bridge sends one, as a small muted
  monospaced-digit label beside the row title and in the detail header (tasks:
  `T12 · BUS-123`, Linear's identifier kept). A task row always leads with a
  number in its own column: the ref, or Linear's identifier when the Bridge
  sends none, so every task has a unique number (owner, 2026-11-11). Other rows
  without a ref show nothing, so an older Bridge degrades to today's rows. On the phone the hub carries one
  native `.searchable` that filters the current section: a number matches that
  exact ref (`t12`, `Ｔ１２` and `T-12` are `T12`) and any query also matches the
  row's existing text. The Mac keeps its own per-column fields and the same
  matcher.
- A project detail lists its sessions and passes the project to session creation.
- Session transcripts show user and assistant messages by default. Each
  consecutive run of tool calls becomes one collapsed `実行 N件` row, with
  `うち失敗 M件` when any status is failed/error/timeout/cancelled/denied;
  opening it lists each tool name and status, and each row opens its detail.
  Tool rows never carry the `回答` label. The same view is used on iPhone and
  the Mac detail column; grouping is display-only and leaves Bridge data intact.
- On Mac Catalyst (`laaDesktop` only) Work keeps the section switcher above a
  list column and a detail column. Sessions, projects, tasks, routines and
  skills select into the right column without a push; rows keep a persistent
  selection, hover and context menus. The detail scrolls independently, long
  session/task/project text uses the readable width, and the phone layout is
  unchanged. Empty, loading, error, offline and unpaired states stay inside the
  same split without collapsing the list.

- A task's detail (row menu 詳細・コメント, `laa://work/tasks/…`) opens the full client:
  description editing, comments/replies, history, children, relations, links and private
  files. Its browsing list (owner/all/active/backlog, projects, cycles, saved views) and the
  agent inbox below have no entry on the Tasks screen since 2026-11-11; the code is kept. Writes use the protected draft store and a
  viewer/device-bound operation ledger; uncertain outcomes require readback before retry.
- Agent mode supplies an app-owned inbox for owner-assigned/created/subscribed issues
  and mentions; local read/archive state is separate from Linear. Native personal
  inbox access is an explicit later configuration switch. New activity calls the
  common notifyOwner path; real delivery belongs to the parent integration gate.
- Protected device/filter caches precede network reads. Task links use
  laa://work/tasks/<UUID or identifier>. Session hints come from issue text/comments
  and current session-list data, always labeled as inferred.
- Owner lists filter open states on Linear; archives use a separate query.
  Bridge owner/legacy lists use 45-second stale-while-revalidate snapshots.
  All Linear write transports invalidate both snapshots and fence in-flight refreshes.
  Agent inbox synchronization runs in the background, retains its last complete
  snapshot and reports retryable synchronization status before the first snapshot.

**Owner check on the device**
- Create a task for Monet and choose a model: the form shows 「Monetが取得して、完了まで進めます。」 and the new row shows 担当 Monet with 取得待ち.
- A task whose session is running shows its 完了 disabled with 「実施中のため、終わってから完了できます」; swipe 完了 on a queued task, read the confirmation and see the row leave at once.
- Tick two boxes: nothing changes in Linear and 「選択した2件を完了にする」 appears under the controls; press it and both rows leave. In a detail, 完了にする beside the number asks first.
- Tap a 判断待 status and the conversation it names opens; light Assigned and relaunch to see the choice kept; tap it again and every task is back.
- The controls are one line: Created, Assigned, then All with its count beside Genre; the first section starts right under it.
- Usage (owner, 2026-12-11, `docs/laa/USAGE.md`): each AI Ultra (N) (Others) card ends with Gemini Web 5h and 7d, the Gemini app Task meter of that account (remaining % and the reset the page names; 更新待ち while a reading is past its age or reset, never a stale number). ChatGPT (Pi) and Refuseless stand in On Hold only while the feed reads them. A daily reading turns Stale only after missing its next run (30 h, not 24 h). An unread value names its reason (規約同意待ち, Ultra 1で計測, 要ログイン, 未設定, 更新待ち); only a reasonless failed read says 未取得.

**Open gaps**
- Decision replies, child-session creation and provider parity belong to Tasks
  15 and 16; preflight model resolution is unavailable in the current API.
- Production Bridge integration and real-account Linear mutations await the
  parent's integrated gate. Live list/detail reads are verified separately;
  simulator CRUD uses synthetic data.

**Checked:** 2026-12-11, laa/harness-master-final-20261210 (Usage: Web Gemini 5h/7d rows per AI Ultra (Others) card, On Hold cards only while the feed lists them, daily readings stale after 30h, unread rows name their reason; `LAAUsageV2ModelTests`, `bridge/test/usage-sources.test.mjs` and the usage-meters suite; iOS build-for-testing); 2026-12-09, laa/venice-app-text-20261209 (the task board no longer files a title under AI for the retired provider name; parse-checked, tests not run); 2026-12-09, laa/work-image-resize-20261209 (follow-up pictures fit without a shrink request: `LAAWorkTests.testWorkPicturesFitTheUploadWithoutAskingToShrink`; `laa-app-gate pre hortensia`); 2026-12-07, fix-pending-launch-dismiss (破棄 and sheet-open pruning of unconfirmed launches: `LAAWorkSessionSubmissionTests` on Mac Catalyst; `laa-app-gate pre hortensia`); 2026-12-06, laa/ui-refresh-integration (laa/ui-refresh-tasks 4baf0e298: heading band removed on the iPhone, Campanula genre word; `LAATaskBoardTests`, `LAAChatDesignTests`, Mac before/after captures, `laa-app-gate pre hortensia`); 2026-11-28, laa/v2-design-residual (the Tasks list's closing caption is a clear row on the paper in the secondary style, not a section footer on an opaque band; task detail and editor say Milestone and Cycle); 2026-11-27, laa/v2-design-textmax (at the largest text sizes the task controls take a second line, the select box stops growing at 24 pt so it stays inside the margin and off the task number, a project row puts its name on its own line, the Requirements heading shrinks before breaking, and the task detail's property icons widen instead of running into their labels); 2026-11-27, laa/v2-design-polish (Projects' New moves to the top bar (`work.projects.new`) and search sits on the paper (an opaque field with a rule, radius 12), so the screen keeps three glass groups: top bar, switcher, tab bar; Tasks' controls are text toggles and menus with short English labels, section icons plain with no tile or sparkle, the run status plain text, rows ruled on the paper; task detail ruled, the genre prefix and a repeated 担当 dropped, empty sections left out, add actions as `+` in each section heading; a decision is ▲); 2026-11-26, a7648be3 (Wave 2 Work and Usage code paths); 2026-11-23, laa/c5-staff-models (routines: 「停止中（n）」 for `state` paused, closed at first on the phone and the Mac, and the 「常時」 band; `LAAWorkTests` `testPausedRoutinesFoldAndResidentOnesEndTheDay` with the Bridge's optional `authorModel`/`authorEffort`, `LAAWorkLinearUITests` `testRoutinesFoldThePausedOnes` light and dark on `LAA 16 Pro Max` against `scripts/laa/work-ui-fixture.mjs`, the Mac Catalyst window closed and opened by a click, light and dark; on the real Bridge after a57066c1, 「停止中（9）」 closed and opening); **Checked:** 2026-11-14, laa/final-tasks (the range as two glass toggles, 自分が作成 and 自分が担当, with 自分に関係 removed, and the quick filters and the archive moved into one count menu beside ジャンル, so the controls are one line; on iPhone 17 Pro against `scripts/laa/work-ui-fixture.mjs`: `LAATaskRunTests` 14/14, `LAATaskBoardTests` 15/15, `LAATaskControlsSnapshotTests` 2/2 (440 pt, the Mac column and 402 pt, light and dark), `LAATaskRunUITests` range toggles 1/1, `LAAWorkShotsUITests` list shots 2/2 and task board 1/2, `LAAWorkLinearUITests` create/edit/archive 1/1, `LAADecisionUITests` overview 1/1; 37/39 in all. The task board's last step, the detail's 完了にしますか？, failed once in light and once in dark across two runs and passed in the other; `LAAWorkLinearUITests` Work screens is the known master failure (its row sits below a 402 pt screen)); 2026-11-12, laa/model-effort-split (the task form's model and effort as two pickers; see the commit for the checks run); 2026-11-12, worktree-agent-ae0e0f99bc660fcaa (task completion by picking: the select box, the batch bar under the controls and its one confirmation when a session is archived, refusals kept picked, an unknown outcome stopping the batch, a completion pending for another task never replayed, a quiet read leaving a write's refusal on screen, and the detail's small 完了にする capsule; `LAATaskRunTests` 13/13, `LAATaskBoardTests` 15/15 and `LAALinearTaskTests` 9/9 on `LAA 16 Pro Max`; against `scripts/laa/work-ui-fixture.mjs` `LAATaskRunUITests` 12/16 and `LAAWorkLinearUITests` 3/6, whose 7 failures (task and decision shots, Work screens, skills) fail the same way on master 6ff83c25, and `LAAWorkShotsUITests` task board 2/2; the Mac Catalyst window driven by clicks against the same fixture: Space, Return, Enter and Esc on the focused list write nothing, two picks complete together, a filter drops the picks, the session confirmation and the detail's confirmation; light and dark shots on both). 2026-11-11, worktree-agent-a8f5e490e74c3f714 (Mac split session panes: the layout tree, the pane heading, drag and drop, the Pane menu; `LAAWorkPaneLayoutTests` 18/18, `LAAWorkDesktopTests` 2/2, `LAAWorkTests` 39/39 and `LAAWorkSessionUITests` 16/16 on `LAA 16 Pro Max` against `scripts/laa/work-ui-fixture.mjs`; the Mac Catalyst window driven by clicks, drags and the Pane menu's keys against the same fixture, light and dark shots; the phone's list and session detail unchanged). 2026-11-11, worktree-agent-aadd9fe6ec6d74fcf (task list redesign: genre sections with folding, the four groupings, quick chips, the circle with a 1.4 s hold, Linear's project and labels from the Bridge, the property list in the detail, the section value and equatable rows; `LAATaskBoardTests` 14/14, bridge `linear-owner-tasks` tests, and the Work task UI tests on `LAA 16 Pro Max` and the Mac Catalyst window against `scripts/laa/work-ui-fixture.mjs`; see the commit for the counts). 2026-11-11, worktree-agent-aa67fa8ebdbcc3c60 (Work list redesign: the Tasks pulldown with the archive in place, task numbers with the Linear identifier as fallback, the routines day tree without the staleness note, done/error marks, list text at the detail screens' sizes; see the commit for the checks run). 2026-11-09, laa/tasks-ui (the Bridge's execution record: statuses, the three filters, AI assignee with a model, completion, 15-second refresh, and the 403 refusal on a device without `sessions:write`). Built after merging master 1fd6b9e4: build-for-testing exit 0. Unit: `LAATaskRunTests` 10/10, `LAALinearTaskTests` 8/8, `LAALinearTaskIntegrationTests` 3/3, `LAADecisionTests` 9/9, `LAADecisionSnapshotTests` 2/2. On `LAA 16 Pro Max` against `scripts/laa/work-ui-fixture.mjs`: `LAATaskRunUITests` 11/11 (create with Monet + Opus 5.5 XHigh, staff refusal keeping the form and saving as 社長, the running refusal, both completion paths, the status link, the long free answer, and four shot runs), `LAAWorkLinearUITests` create/edit/archive and seven edits 2/2, `LAADecisionUITests` 5/5. 440 × 956 pt light/dark captures compared (task list and states, create form, completion confirmation, decision free answer, session question). The sheet environment check reports 0 (`scripts/tests/test_check_sheet_environment.py` 22/22). The real Bridge's `insufficient_scope` and the real Linear writes remain for the parent's integrated gate.
2026-11-09, laa/chat-composer-dots-cron (scheduled runs out of the session lists, short numbers and notices); 2026-11-08, e5927541 (short numbers and the Work search).
Unit tests decode every kind with and without `ref` and cover the matcher; `LAAWorkRefUITests` runs on LAA 16 Pro Max
in English (US) against `scripts/laa/work-ui-fixture.mjs` for the default Tasks
section, no Priority tab, refs in the five lists and their details, and `t12`
finding T12; light/dark 440 × 956 pt captures of the task list, session list and
active search sit beside the same master captures. Bridge-side assignment is a
separate candidate.

Checked 2026-11-02, f5633702 (laa/work-tab). Debug build and 34 related Swift/UI tests
passed (33 in the full run and the corrected CRUD test in its targeted rerun).
Bridge tests: 381 passed. Six Work sections and the AI usage settings destination
were captured in light/dark at 440 × 956 pt. Linear list (63 items) and one detail
returned 200 with the real credential; live mutations were not run. Simulator
CRUD uses the synthetic fixture; the AI usage fixture exercises its unavailable
state. Production integration and the owner's device remain separate gates.
Linear full-client extension checked 2026-11-02 at c441450c: 504 Bridge tests passed,
plus 30 focused checks after the final cache fence; 47 fixed documents validate
against the official Linear schema. The 2,000-issue latency fixture measured
23 calls / 11,797 ms before, 2 / 1,014 ms cold and 0 / 0.07 ms warm.
Swift/UI tests and light/dark screenshots are delegated to the parent's single
integrated build; no new simulator verification is claimed here.
Mac desktop checked 2026-11-03 on laa/mac-work after merging laa/mac-shell
3e44ed1c: the Catalyst Debug build-for-testing passed, LAAWorkDesktopTests and
LAAWorkToolRunTests ran 5/5, and fixture captures covered Work at 900×600,
1280×820 and the display's 1280×1050 cap in light/dark. A 1680×1050 window
could not be set on the 1440-pt-wide display; the parent's larger-display run
remains the wide-window check. iPhone classes are delegated to the integrated
gate.


## LAA decision board

The LAA Work hub's second section, `Decisions` (after Sessions, before Tasks and Routines), lists what agents are waiting for the owner to decide: records an agent posted with `laa-bridge decide add`, and Paseo conversations whose own question is pending. A row reads as what to decide, with one quiet line for the source, the deadline and the recommended choice. The detail offers large choices with the recommended one first and a free answer that is visible from the start; the answer goes back to the conversation that asked, with a short confirmation when it arrives. An answer that did not arrive stays on the board marked 届いていません with a retry.

**Siblings:** the Bridge decision store, delivery and CLI · the session decision
read and reply (`LAAWorkSessionDecision`) · Work hub pills and links · owner
notifications (`decision.new`, `decision.failed`, deep link) · Mac badge push
read (`Conduit/ConduitApp.swift`) · All Staff request list (`Conduit/LAA/Groups/LAAAllStaffFollowups.swift`) ·
Mac Work sections · the Bridge's decision images (`laa-bridge decide add --image`,
`GET /v1/decisions/:id/images/:img`, retention) and the HQ rule, kept outside
this repo, that a decision about looks carries pictures (RUNTIME 「判断ボード」)

**Code**
- App: `Conduit/LAA/Work/Decisions/LAADecisionModels.swift`, `Conduit/LAA/Work/Decisions/LAADecisionBoard.swift`,
  `Conduit/LAA/Work/Decisions/LAADecisionBoardView.swift`, `Conduit/LAA/Work/Decisions/LAADecisionDetailView.swift`,
  `Conduit/LAA/Work/Decisions/LAADecisionCelebration.swift`, `Conduit/LAA/Work/Decisions/LAAToolProposalModels.swift`,
  `Conduit/LAA/Work/Decisions/LAAToolProposalBoard.swift`, `Conduit/LAA/Work/Decisions/LAAToolProposalBoardView.swift`,
  `Conduit/LAA/Work/Decisions/LAAToolProposalDetailView.swift`; the shared card and Mac list/detail of the three decision-family lists (Findings retired 2026-12-12):
  `Conduit/LAA/Work/Decisions/LAADecisionCard.swift`; summary formatting:
  `Conduit/LAA/Work/Decisions/LAADecisionFormattedBody.swift`; pictures and the viewer:
  `Conduit/LAA/Work/Decisions/LAADecisionImages.swift`; links: `Conduit/LAA/Work/Decisions/LAADecisionLinks.swift`; hub section and segment count: `Conduit/LAA/Today/LAAWorkHub.swift`;
  links `laa://work/decisions[/<id>|/proposals[/<id>]]`: `Conduit/LAA/Work/LAAWorkSessionCache.swift`; native questions reuse
  `Conduit/LAA/Work/LAAWorkSessionDecision.swift`
- Bridge: `bridge/src/decisions/store.mjs`, `bridge/src/decisions/service.mjs`, `bridge/src/decisions/settled.mjs` (flow-settled withdrawal), `bridge/src/flow/pipeline.mjs`, `bridge/src/routes/decisions.mjs`,
  `bridge/src/cli-decisions.mjs`, `bridge/src/cli-monet.mjs` (trusted proxy), `bridge/src/routes/monet.mjs`,
  `bridge/src/tool-proposals/store.mjs`, `bridge/src/tool-proposals/service.mjs`, `bridge/src/routes/tool-proposals.mjs`,
  `bridge/src/cli-proposals.mjs`, `bridge/src/business/brand.mjs`, `bridge/src/business/policy.mjs`,
  `bridge/src/business/compliance.mjs`, `bridge/src/business/figures.mjs`, `bridge/src/business/actions.mjs`,
  `bridge/src/business/ultra.mjs`, `bridge/src/business/service.mjs`, `bridge/src/routes/business.mjs`,
  `bridge/src/cli-business.mjs`;
  contract: `bridge/README.md`, `docs/laa/BRIDGE.md`; design: `docs/laa/DESIGN.md`
- Tests: `ConduitTests/LAADecisionTests.swift`, `ConduitTests/LAAStopgapTests.swift`, `ConduitTests/LAADecisionSnapshotTests.swift`,
  `ConduitTests/LAADecisionMediaTests.swift`, `ConduitTests/LAADecisionFormattingTests.swift`, `ConduitTests/LAAToolProposalBoardTests.swift`,
  `ConduitUITests/LAADecisionUITests.swift`,
  `scripts/laa/work-ui-fixture.mjs` (`/decisions/images`; `WORK_FIXTURE_DECISIONS=showcase|showcase-settled|showcase-delivery`), `bridge/test/decisions.test.mjs`, `bridge/test/flow-pipeline.test.mjs`,
  `bridge/test/tool-proposals.test.mjs`, `bridge/test/business.test.mjs`

**Rulings**
- Answered decisions of the last 24 hours sit in one Answered section, closed at first on the phone and the Mac
  (2026-11-28, decision delegation; replaces the bottom 「Monetが決めた件」 group and the 2026-11-23 rule that an
  answered row left at the next read). The header reads `Answered 3`; the whole line opens it, and on the Mac → and
  ← open and close it while ↑ ↓ skip it when closed. It lists `status: "answered"` records whose delivery is done,
  newest first, filtered on the client too by `answer.answeredAt` under 24 hours (no time, not shown). A Monet
  answer reads 「Monetの回答 · <choice>」 with Monet's one-line reason under it and opens the detail where it can be
  overturned; the owner's answer reads its choice alone, 「社長が変更 · <choice>」 after an overturn
  (`overturned`), and opens read-only. An answer sent here joins Answered at once. A failed or pending delivery is
  not folded away: it stays under Open with its retry or 「会話が空き次第、自動で届けます」. A read that crossed the
  answer cannot put the row back under Open, nor Monet's answer back over an overturn. With nothing waiting, the
  board says 「判断待ちはありません」 above a non-empty Answered. The Work tab's badge is read again on every
  activation, not only while the Work hub is open.
- One Bridge client and one reply path: board answers post to `/v1/decisions/:id/answer` and `/retry` with the
  request ID kept until the outcome is known; native questions use the existing session decision endpoints.
- The free answer is an always-visible field under the choices, headed 「選択肢以外で答える」 and captioned
  「選ばずに書くと、その内容で答えます。」. Writing in it selects その他, so nothing has to be tapped first; it
  sends `optionIndex: null` (present, not omitted) with the words in `note`. A native question's reply card uses
  the same heading and prompt beside its options. The earlier 「その他（自由記入）」 card only inserted its field
  after a tap and, under a long decision, sat below the fold with the send button still disabled, so the screen
  read as choices-only.
- `ref` and `sourceRef` may be null until the refs work merges; the row then shows the conversation name alone.
- The board is one of Work's sections, not a card above them: Projects · Sessions · Decisions · Tasks · Routines.
  Work opens on Projects (owner, 2026-11-23; on Sessions from 2026-11-11); the segment reads `Decisions 3` while anything waits, and a decision link selects the section
  and opens the record (owner, 2026-11-11; replaces the three-row summary above the sections and the board chosen
  first when it had items). The Sessions menu no longer repeats it. A Bridge without the route (404) shows
  「Macのアップデート待ち」.
- The confirmation is one checkmark, a success haptic and one line; Reduce Motion keeps it to a fade. No glow,
  confetti or new colours.
- An answer to a conversation that is still working is held, not failed (owner, 2026-11-13: 「decisionが送信エラー
  多発」): the Bridge keeps it `pending` with `waiting: true` and delivers it itself when that turn ends. The board
  keeps the row and reads 「会話が空き次第、自動で届けます」 with no 「届け直す」 and no attention colour; 「届いていません」
  is only for a stopped Paseo, an unconfirmed send or a wait that expired.
- A decision whose asker is gone leaves the board on its own (owner, 2026-11-14: 「もうその判断はないはずなのに、
  これが残ってしまう」): an open record past its deadline, or whose conversation Paseo reports archived or missing,
  is withdrawn; a saved answer whose conversation is archived or missing turns `delivery.state: "gone"` instead of
  failed, with no 「届いていません」 notice, and `/retry` refuses it (`decision_closed`). Paseo being unreachable is
  not proof of either. The app drops a withdrawn or gone record from the board whenever it reads one. A short Paseo
  id given to `decide add` is resolved to the one full id it names, so delivery can find the conversation.
- A refused answer says why and keeps the words (owner, 2026-11-23: a 1,000-character answer got 400 and read as
  「Macからデータを取得できませんでした」). The free answer takes what the Bridge takes, 8000 Unicode code points
  (`ANSWER_NOTE_LIMIT`); the field counts only from 7,600 (「残り400字」), past the limit reads 「n字多すぎます」 in
  the attention colour and the send waits. A 4xx refusal shows the Bridge's Japanese message
  (`decision_note_too_long`, 制御文字), else a sentence about the answer, never the connection; 401/403/404/409/429
  and outcome-unknown errors keep their existing wording. The board keeps the typed answer per decision until one
  is recorded, so a refused or failed send, or closing and reopening the decision, leaves it to send again.

- Decision-family lists (`Decisions`, `Findings`, `Campaigns`, `Proposals`) draw every row as one shared `LAADecisionCard` (owner, 2026-12-06: 「各カードのような感じにして」; `docs/laa/DESIGN.md` and HQ DESIGN.md exception `decision-card`; replaces the 2026-11-28 ruled rows): `surface` fill, 1 px `separator` outline (1 px `link` outline when selected on the Mac, fill unchanged), radius 16, 16 pt padding, 12 pt gap between cards on the iPhone with list separators hidden, no glass, no shadow, no nested cards and no plum fill. An urgent or delivery-failed card carries a 2 pt `attention` spine on its left, inset 16 pt top and bottom. Structured rows replace the single `·` meta string: ref + category shape and label (`■`/`□`/`●`) + trailing deadline or status (`▲` in `attention` when urgent), title, summary, key line (`推奨`/`対応案`/`特典`/`費用`, or the settled answer with an optional 44 × 44 chosen-option thumbnail), foot line (source capped at 42% width, photo glyph, Monet-queue mark) and an inside-card note row (`Resend` is a sibling button outside the card's `Button`, so `work.decision.retry.<id>` stays its own control). All four Mac boards share `LAADecisionListDetail` (432 pt list column, 1 px vertical rule, detail on `bg`). At accessibility text sizes the header, foot and note rows stack without single-glyph truncation; Reduce Motion drops the spring animations. A native question's reply card has one heading per request (`Question`, or the tool's name), one accent primary (`Send`, or `Allow` for a tool), `Deny` as a secondary glass button beside it (stacked when the text is too large) and a `Refresh` link; the buttons carry `work.session.decision.send|allow|deny|recheck|refresh`.
- Board items a requirement flow raised leave the board once the work behind them settles (owner, 2026-12-06: 「出直しが収束しないとかいう変なやつがあるので片付けて」, J27 `手直しが収束しません`): the Bridge withdraws them with `withdrawReason: "flow_settled"` and no notification, so they drop out of Open and the badge without an app change (see `docs/laa/BRIDGE.md`). The rework-limit item is one per package; a repeat joins it.
- Unanswered Monet-lane items never appear on the phone list or the Mac board (2026-12-07, laa/decision-owner-view-20261207): `LAADecision` decodes optional `audience` (`"owner"` or `"monet"`) and defines `hidesFromOwnerBoard` (`true` when `audience == "monet"`, or `audience` is absent and `isMonetQueue`, and `!isSettled`; explicit `audience` wins over `category`; `needsOwner` and `countsTowardBadge` keep their meaning). `LAADecisionBoard.apply()` drops `hidesFromOwnerBoard` items from `items`, including when restoring the cached snapshot, so an older Bridge or stale cache cannot draw them; `Conduit/ConduitApp.swift` applies the same `!hidesFromOwnerBoard` guard to its Mac badge read. Open lists only what the owner must answer or resend with no open-row `Monet担当` mark or open Monet section; `回答済み` keeps `Monetの回答`, its reason and the overturn, and a decision opened by its own link still loads via `GET /v1/decisions/<id>`.
- Pictures and links (D-17, owner 2026-11-27: 「ウィジェットの画像案が判断ボードから見れない」). A record's
  `images` (missing on older records, read as none) load through the decision's own auth with a memory and
  Caches copy revalidated by ETag once per launch. General pictures sit under the summary (one at the column's
  width, several in a sideways strip); an option's picture is a 72 pt square laid over the row's right end, so the
  row still chooses across its full width and only the picture opens the viewer. The viewer pages through every
  picture (general, then by option), zooms by pinch and double-tap, pans while zoomed, and closes with its button
  or Esc on the Mac. A picture the Bridge removed (410, or 404 `decision_image_not_found`) reads
  「画像は削除されました」 in its frame; nothing else shows an error. A summary is laid out as paragraphs,
  bullets and numbered items rather than one wall of text, including legacy records whose numbered items were
  packed into one line; internal `詳細` references and `/Users`/`/Volumes` paths move into a closed
  「詳細・参照パス」 group. Its inline markup is only `**bold**`, `` `code` `` and Markdown links, and a bare
  http(s) address keeps the full target behind a compact label. A Markdown link never hides its target
  (2026-11-29, laa/decision-link-host): a plain label reads 「<label>（<host>）」, and a label that reads like an
  address (a scheme, `www.` or a domain, judged after NFKC folding with 。 and ｡ as dots) or carries invisible or
  direction-changing characters is replaced by the real target's compact label, which drops such characters
  too. Every label shows the host whole and as typed (percent-encoded, without `www.`); only the path and query
  are shortened. An option's detail and the impact still treat
  http(s) addresses as plain-text links through `LAADecisionLinks` (never parsed as Markdown): the in-app browser
  on the iPhone, the default browser on the Mac; VoiceOver reaches an option's links as actions. A row with
  pictures adds one `photo` glyph after its title and 「画像あり」 to its label; a record without pictures looks
  and answers as before.

**Owner check on the device**
- Open a production-sized decision and write the answer in 「選択肢以外で答える」 without tapping any card; it should reach the conversation that asked and leave the board.

**Open gaps**
- The segment count refreshes when the hub appears, every 15 seconds while it is active, or when the board is
  pulled; the tab badge also on each activation. There is no push-driven refresh yet.
- A native question's detail shows the existing session reply card, not the board's large choice cards.
- An option carries one picture; a second per option is not shown (the CLI accepts one).
- In an option whose detail holds a link, the link is laid over the row (a Button takes the taps of links in its label), so the rest of that detail line neither chooses the option nor dims on press; the mark, label and picture still do.

**Checked:** 2026-12-07, laa/decision-owner-view-20261207 (`LAADecision.audience` and `hidesFromOwnerBoard`, `LAADecisionBoard.apply()` and cached snapshot drop guard, removal of open-row Monet section/`Monet担当` on phone and Mac while preserving settled `Monetの回答`/reason/overturn and direct link `GET /v1/decisions/<id>`, Mac badge read guard in `Conduit/ConduitApp.swift`, `LAADecisionTests` / `LAAOwnerConfirmationQueueTests` / `LAADecisionSnapshotTests` / `scripts/laa/work-ui-fixture.mjs` updated to owner-audience contract, `laa-design check`, `laa-app-gate pre`/`post hortensia`); 2026-12-06, laa/ui-refresh-integration (laa/ui-refresh-decisions f6f89badc: shared `LAADecisionCard` and `LAADecisionListDetail` across Decisions, Findings, Campaigns and Proposals, synthetic showcase/settled/delivery fixtures and findings/campaigns/proposals routes, Mac 1280 × 820 light/dark captures and click-through, `laa-app-gate pre hortensia`; laa/ui-refresh-bridge-decisions 32f8be985: 'settled flow withdraws its open decisions', 'the tick withdraws settled items when nobody reads the board', 'the rework-limit escalation raises one item per package while it is open' in `bridge/test/flow-pipeline.test.mjs` and `bridge/test/decisions.test.mjs`); 2026-11-29, laa/decision-link-host on a3728e8db and laa/decision-link-host2 on 73116a2bf (Markdown link labels name the target host, an address-like label shows the real target, the host is never shortened or decoded; `LAADecisionFormattingTests`); 2026-11-28, laa/decision-delegate (Answered: settled answers of 24 hours, closed at first, Monet's and the owner's rows, overturn from the detail; `LAADecisionTests` sources for the 24-hour filter, Monet vs owner rows, the closed default, the merge and tolerant decoding; `LAADecisionSnapshotTests` sources list two settled rows; built with `laa-app-gate pre hortensia --skip-checks` (generic iOS and Mac Catalyst Release); no simulator run, per the 2026-11-27 rule); 2026-11-28, laa/decision-board-visual (ruled rows and English section labels on the board, the plum rule out of the text, the native question card's Send/Allow/Deny/Refresh buttons); 2026-11-27, laa/decision-media-app (D-17 pictures and links: the Work fixture's `/decisions/images` serves J5 with five pictures (720×480 PNG thumb with its ETag, 304 on If-None-Match, 410 `decision_image_expired` for option C). `LAADecisionMediaTests`, `LAADecisionTests` and `LAADecisionSnapshotTests` 32/32 (Mac mini, merged v2); `LAADecisionUITests` 15/15 on the MacBook at ce865866 (and on the Mac mini at 1342ca65), after r7–r13 caught a link tap inside the option Button choosing the option, a picture overlapping the next row, the option link found twice, and a removed option picture VoiceOver never heard (its button now says 「…の画像、画像は削除されました」); the picture strip, option pictures, 「画像は削除されました」, the viewer's double-tap (100%→250%), pinch, paging and close, and both links opening the in-app browser without choosing. The viewer hides the status bar. On the Mac (dev build on the MacBook at 0b7fd7a9, window shots against the fixture): pictures, option pictures and the removed line in full, double-click zoom, and Esc closing only the viewer (the board list had taken Esc and cleared the selection). A record without pictures matches master 6a8e1f77 (before 1/1; pixel ratio detail 0.077 with the clock, list 0.0009). laa-design check: 0 errors on the five decision files and on the list and no-picture detail shots; the full-screen viewer reads as low whitespace by design); 2026-11-23, laa/stopgap-20261123 (answered rows leave and the last answer empties the board: `LAADecisionUITests` (testAnsweringTheLastDecisionEmptiesTheBoard, testChooseRecommended), `LAAStopgapTests`); 2026-11-23, laa/c5-staff-models (a refused long answer keeps its draft and shows the Bridge's message: LAADecisionTests with a stubbed 400 `decision_note_too_long`, the 7,600/8,000 count; `LAADecisionUITests.testALongAnswerIsCountedAndARefusalKeepsIt` against work-ui-fixture's `/decisions/note-limit-600` (the older Bridge's refusal): 8,001 characters held with 「1字多すぎます」, a refused 1,000 kept through close and reopen; the live Bridge took 1,500 (200) and refused 8,001 (400) in the parent's check); 2026-11-14, 6cf44994 (laa/app-final): a gone asker retires the decision (bridge decisions tests 29, LAADecisionTests), the five 「届け直す」 rows left from not_found deliveries leave the board once the Bridge restarts.

## LAA campaign decisions

Migrated out of Hortensia to Magnolia (`/offers?tab=campaigns` / `/campaigns`) on 2026-12-17 (`req_421cf3ee4ead`, `req_f6073392fe49`). Hortensia's Work › Decisions section now shows `Decisions` and `Proposals` only; the shared Bridge route remains here as the single backend for Magnolia and compatible clients, serving confirmed eligible offers (`懸賞`, `登録特典`, `助成金・補助金`, `機能追加`, `利用者特典`, `セール`) from the campaign-hunt v4 ledger.

**Siblings:** campaign-hunt routine and ledger `list`/`decide` (skill repo) · Bridge route and README · Magnolia Campaigns UI

**Code**
- Bridge: `bridge/src/routes/campaigns.mjs`, registered in `bridge/src/routes/index.mjs`; contract: `bridge/README.md`
- Tests: `bridge/test/campaigns.test.mjs`, `ConduitTests/LAAToolProposalBoardTests.swift`

**Rulings**
- The Bridge runs the skill's `list` and `decide` commands, never reads the ledger file, and forwards only allowlisted fields. Clients ask for `?kind=all&status=all` for local search; omitting `kind` keeps the older site-only route.
- HO-20–23 (2026-11-26): the routine verifies conditions at runtime against 1Password and logs only the eligibility result/reason. Applied rows require a read-back receipt; deals never take a decision.
- Read with `sessions:read`, decide with `sessions:write` and `Idempotency-Key`, the decision board's scopes; no new scope. Choosing twice records the same state, so a failed attempt frees its key.
- Kinds, actions and categories are open strings. Unverified and expired rows are filtered in the ledger, Bridge and app, with deadline days evaluated in Asia/Tokyo.
- 2026-12-17: removed the Hortensia SwiftUI campaign board, polling, and sub-tab; campaign browsing, filtering, and decisions live exclusively in Magnolia.

**Owner check on the device**
- Open Hortensia Work › Decisions and confirm only `Decisions` and `Proposals` appear (no `Campaigns` sub-tab). Open Magnolia › Campaigns to view and manage campaigns.

**Open gaps**
- None in Hortensia; future campaign ledger extensions are scoped alongside the campaign-hunt skill and Bridge contract.

**Checked:** 2026-12-17, laa/remove-campaigns-ui-20261217 (removed Hortensia Campaigns UI/board/tests/fixtures while retaining shared Bridge `/v1/campaigns` route for Magnolia; verified Bridge tests, repo checks, `laa-design check`, and build gate).

## LAA answers from a notification, and which Mac notifications arrive

A decision on the board, a Work conversation's one question, and a Work conversation's one tool approval can be
answered from the notification's own buttons: on the iPhone, on the Mac, and on the Apple Watch, which mirrors the
iPhone's notification and hands the tap back to the iPhone app. The answer goes to the same decision, or to the same
pending request of the same conversation, which then continues. The board stays as it is. Settings > Notifications >
Work chooses, kind by kind, which of the Mac's notifications arrive, arrive quietly, or do not arrive.

**Siblings:** the Bridge's notification egress, metadata and preferences · the board's answer route (`quick`) and
the session `quick-reply` route · the notification service extension (buttons, quiet delivery) · the app's
notification delegate (the tap, the notices, the retry) · the call category's registration, which must keep the
answer categories · Settings > Notifications > Work · the Apple Watch (mirrored; no Watch code) · Mac Catalyst (the
same extension and delegate) · the decision board and the session reply card (unchanged) · calls from an employee
(when asked only; `scripts/laa/check-call-policy.py`)

**Code**
- Shared: `Shared/LAANotificationMeta.swift` (LAANotificationMeta, LAANotificationActions)
- Extension: `ConduitNotificationService/NotificationService.swift` (decorated)
- App: `Conduit/LAA/Work/Decisions/LAAQuickAnswer.swift` (LAAQuickAnswerCenter, LAAQuickAnswerStore,
  LAAQuickAnswerNotifications), `Conduit/ConduitApp.swift` (didReceive, willPresent, the retries),
  `Conduit/Services/PushNotificationService.swift` (laaBridgeNotification), `Conduit/Voice/HermesCalls.swift`
  (registerCategory), `Conduit/LAA/NotificationPairing/LAAWorkNotificationSettings.swift`,
  `Conduit/Views/AuxiliaryViews.swift` (the section's place)
- Bridge: `bridge/src/notify/index.mjs` (encodeNotificationSessionId), `bridge/src/notify/preferences.mjs`,
  `bridge/src/routes/notifications.mjs`, `bridge/src/sessions/quick-reply.mjs`, `bridge/src/sessions/service.mjs`,
  `bridge/src/decisions/store.mjs`, `bridge/src/decisions/service.mjs`, `bridge/src/notify/completion-report.mjs`,
  `bridge/src/routes/monet.mjs` (verified request trigger), `bridge/src/owner-surface.mjs` (agent-only language gate);
  contract: `bridge/README.md`,
  `docs/laa/BRIDGE.md`
- Call policy: `scripts/laa/check-call-policy.py`
- Tests: `ConduitTests/LAAQuickAnswerTests.swift`, `ConduitTests/LAACallPolicyTests.swift`,
  `ConduitTests/LAAWorkNotificationSettingsSnapshotTests.swift`, `ConduitTests/LAAChatVisibilityFilterTests.swift`,
  `bridge/test/notification-quick-reply.test.mjs`,
  `bridge/test/notify-lanes.test.mjs`, `bridge/test/notify-completion-report.test.mjs`,
  `bridge/test/ambient-wave3.test.mjs` (off-production request-to-report rehearsal), `scripts/tests/test_laa_check_call_policy.py`

**Rulings**
- The Bridge's own facts ride in the push's `session_id` as `laa-bridge:<link>#<base64url JSON>`, within the
  notifier's 512 bytes: the notifier seals a fixed set of fields, and the plugin is not changed. The link is
  unchanged and the metadata is a fragment, so an app from before this still opens it. Only option labels are ever
  shortened to fit; the answer is an index, so a shortened label changes nothing but the button's text.
- The buttons act only on what the sealed push says. The app verifies the envelope again when a button is tapped and
  reads the decision or conversation from that, never from the notification's visible fields, its category, or
  anything the extension wrote. A push that does not verify gets no answer and a notice saying so.
- The same question, or nothing: a board answer names its decision id, which the link must also name; a
  conversation's answer carries the hash of the pending request it was asked with, and the Bridge refuses it
  (`pending_request_changed`) once that request is no longer the one waiting.
- One answer per notification. The request id and Idempotency-Key come from the sealed message's id, so the same tap
  repeated, on the Watch and then the iPhone, is a replay, and a second, different choice from the same notification
  is refused on the device.
- Nothing after the deadline: the extension leaves the buttons off a decision already past it, the app sends nothing
  past it, and the Bridge refuses a `quick` answer past it (`decision_expired`). The board itself still takes an
  answer after the deadline, as before.
- Out of reach of the Mac, the answer is kept in a file on the device and sent again with the same request when the
  app is next in front or a push wakes it, for at most a day and never past the deadline; then it is dropped and the
  owner told. The owner is told once that it is waiting, not at each attempt.
- Every answer button needs the device unlocked (`authenticationRequired`): a locked iPhone asks for the owner, a
  Watch on the wrist already has. No answer button brings the app forward.
- What became of an answer is a local notification: quiet when it arrived, with sound when the owner has to look
  (refused, saved but not delivered, waiting for the Mac, given up). Tapping it opens the decision or conversation.
- An approval is allowed from a notification only when the notification shows the whole request: the tool's name
  and its input on one line, within 140 characters, nothing cut, only printable ASCII and plain Japanese characters, and nothing shaped like a secret (the text also
  reaches the lock screen). Any other approval says only that one is waiting, has no buttons, and the Bridge refuses
  an allow for it; it is read and answered in the conversation.
- Answer buttons are attached, and a tap acted on, only for a push that came sealed and verifies. A plaintext push,
  even from a pairing that never set up encryption, is shown and opened like any other.
  More than one pending request, more than one question, or a question with no listed choices gets no buttons: it
  opens the app.
- Kinds and defaults: decision, question, approval, error, task, calendar and Monet's report alert; finished turns
  are off by default. Unmarked legacy `finished: quiet` entries migrate once to off; choices with owner provenance
  and other stored levels are preserved. Decision, question and approval cannot be turned off. Settings shares
  one set on the Bridge for every device and shows the report choice only if the Bridge advertises it. Employee chat
  notifications keep their own switches under "Notify me when".
- `monet.report` uses a project/request key and a separate persisted, bounded dedupe ledger. The report route
  requires a verified request, no open decision for its project, and the trusted top-level Monet credential; a Work
  child cannot call it. Child completions, child notices and silent Monet proposals never enqueue a push. The
  extension, Watch mirroring, routine policy and quick-answer routes are unchanged.
- An employee calls the owner when asked (`when_asked`). Calling on its own judgment (`decides`) and about approvals
  and failures (`alerts`) stay off unless the owner turns them on; `scripts/laa/check-call-policy.py` reads every
  employee profile and fails when one has either on. It changes nothing.

**Owner check on the device**
- On the Apple Watch, with the iPhone locked: a decision's notification shows its choices; choosing one is followed by
  「回答を届けました」 and the asking conversation continues.
- With the iPhone off the tailnet: the same tap is followed by 「未送信です」, and by the delivered notice after the
  app is next opened on the tailnet.
- A finished turn does not alert by default. An explicit quiet setting still delivers to Notification Center without a tap on the wrist.

**Open gaps**
- The Watch has no list of waiting decisions of its own; it answers from notifications.
- The answer buttons' category is registered by the extension as the push arrives. Two pushes arriving in the same
  instant can leave the earlier one without buttons; it still opens the board.
- A push shown while LAA is in front on the same device has no banner, as for every other push.
- Physical delivery, the Watch's mirroring and the locked-device prompt need the installed build.

**Checked:** 2026-11-29, 1a6345846 (laa/hortensia-chat-filter: added `proactive` ("Monetの能動通知") and `staff` ("社員からのメッセージ") with `needsMacSupport: true`, `laa://chat/<profile>` deep-link routing on iPhone and Mac, and `LAAChatVisibilityFilterTests`); 2026-11-26, laa/v2-next (report lane and preferences, legacy settings compatibility and offline producer); 2026-11-14, LAA wt-watch-calls-20261114 (Bridge 858 tests; unit tests and snapshots on LAA 16 Pro Max;
paired iPhone and Watch acceptance pending).

## Voice beside the tabs

The gold button beside the tab bar, and where voice goes when it is swapped
for New chat, on a phone and on a split iPad or Mac window.

**Siblings:** the round button (Voice, or New chat by Settings > Appearance >
Main button) · voice in the Chats top bar and a project page's toolbar when
swapped · the chat's own voice button (Starting a call) · a minimised call's
way back · the iPad split layout, with the list shown or hidden (#1164) ·
Tasks and Settings on a wide window · Bots and Bot Chat · group rooms · the
Main button caption

**Code**
- Round button and bar: `Conduit/Views/V2/V2Shell.swift` (voiceButton, tabs, splitColumns' hostsSettings, V2SplitLayout.hasChatVoiceBeside, V2SplitLayout.tabBarUnderList, V2SplitLayout.settingsBesideList, V2MainButtonPreference)
- Swapped voice: `Conduit/Views/V2/V2ChatsView.swift` (trailingControls), `Conduit/Views/V2/V2ProjectPage.swift` (toolbar)
- Caption: `Conduit/Views/AuxiliaryViews.swift` (Main button)
- Tests: `ConduitTests/V2SplitLayoutTests.swift`

**Rulings**
- Swapped, the round button starts a new chat and voice moves to the top bar; a minimised call turns it back into voice (2026-10-17, #707).
- Split, a chat beside the list that shows its own voice button takes voice: the round voice button, and the swapped top bar and project page voice, step aside while it shows; New chat stays. A group room has none, so the list keeps its voice beside one (Eric, 2026-10-26, #1319).
- The round button's touch-and-hold Recent menu goes with it while a chat is beside the list; the chat's own button offers a call or dictation, not Recent, so closing the chat brings the menu back (2026-10-26, #1319).
- Split, Settings opens in the chat's column with the Chats list kept beside it, and the bar stays under the list; a chat tapped there opens in Chats. Tasks and a list shown alone have no list column and center the bar under the screen, at the list column's width (Eric, 2026-10-26, #1319; replaces #1169's bar kept at the leading edge).

**Open gaps**
- Recent isn't reachable beside a chat on a split window (see Rulings).

**Checked:** 2026-10-26, at #1319.

## The open chat in the list beside it

How the list marks the conversation open beside it on a split iPad or Mac
window, so nobody has to match the chat's title to a row (#1363).

**Siblings:** Chats rows (top-level, a nest's job rows, message-search
matches, All's rows from another profile) · a project page's rows · the
Bots list's bot rows (their Bot Chat) and group room rows · Desktop group
chats (a sheet, never beside the list, so nothing to mark) · Settings in the
chat's column and the empty placeholder (nothing marked) · the list hidden,
and a phone (one column) · the drawer shell's persistent sidebar (V2 off) ·
the unread dot and the Running and Approve signals on the same rows · text:
no Settings caption or doc describes it

**Code**
- What shows beside the list: `Conduit/Views/V2/V2Shell.swift` (V2OpenBeside, the v2OpenBeside environment set in tabs(), V2SplitLayout.openBeside, V2RowSelection, V2OpenRowHighlight, v2RowSelection, v2SelectedTrait)
- Rows: `Conduit/Views/V2/V2SessionRow.swift` (V2SessionRow, V2ContentMatchRow), `Conduit/Views/V2/V2ChatsView.swift` (V2ChatsRow's selection, contentSearchRow), `Conduit/Views/V2/V2ProjectPage.swift`, `Conduit/Views/BotRosterView.swift` (BotRosterRow, GroupRosterRow, rosterListRow)
- Drawer shell: `Conduit/Views/SidebarView.swift` (SessionRow's isSelected)
- Tests: `ConduitTests/V2SplitLayoutTests.swift` (testV2SplitListMarksWhatShowsBesideIt)

**Rulings**
- Split, the row of what shows beside the list gets a rounded accent tint with a fine accent edge, as the persistent sidebar marks its open chat, and VoiceOver says Selected. A shape behind the row, so it reads apart from the gold unread dot and the Running spinner on it (2026-10-27, #1371).
- Only on a split window: a phone and a wide window with the list hidden keep their one-column look, the Chats and project rows' faint shade included (Eric, 2026-10-27, #1371: for larger screens with the sidebar).
- A group room takes the chat's place without changing the open chat, so beside a room only the room's row is marked; with Settings or the placeholder in the chat's column nothing is (2026-10-27, #1371).
- Another profile's row in All is never the open chat, whatever its id (2026-10-27, #1371).

**Open gaps**
- None known.

**Checked:** 2026-10-27, added at #1371.

## Chat open elsewhere

What Conduit does when Hermes refuses a send because something else holds the
chat (SESSION_NOT_OWNED): Hermes Desktop or a terminal with a claim, or the
gateway's ledger running other work in it, like another bot's message in a
Bot Chat.

**Siblings:** the composer's offer and automatic takeover · a call's request
in the open chat (Classic, Local Live, the live modes) · a call's request off
screen (CarPlay and Watch calls too) · chats, project chats and Bot Chat ·
Pulse's own takeover · the plugin's takeover route · the idle claim release ·
Settings > Chat > Take over automatically and its caption · the plugin's
update notice

**Code**
- Offer, owner and sentences: `Conduit/Services/ChatTakeover.swift` (ChatTakeoverState.owner, ChatTakeoverClient, ChatTakeoverOutcome)
- Flow: `Conduit/Services/AppState.swift` (noteChatOwnedElsewhere, takeOverChat, chatTakeoverProfile, runChatTakeover, noteChatTakeoverOwner, submitComposerForCall, takeOverChatForCall, sendCallPromptTakingOver), shown by `Conduit/Views/Components/ComposerBar.swift`
- Setting: `Conduit/Views/AuxiliaryViews.swift` (Take over automatically)
- Plugin: `notifier/chat_takeover.py` (take_over_session, gateway_queue_owner), `notifier/dashboard/plugin_api.py` (/sessions/takeover), `notifier/pulse_host.py` (take_over), `notifier/conduit_claims.py` (idle claim release)

**Rulings**
- Only another process's claim is dropped, never while it runs a turn; this dashboard's own claims answer same_host (2026-10-02, #304; notifier #33, #101).
- A call always takes over, whatever the setting, and Take over automatically is on by default (2026-10-21, #1066).
- A Bot Chat's takeover asks the bot's profile, where its claims and ledger live (2026-10-25, #1261).
- While the gateway's ledger holds the chat, nothing is dropped: the route answers busy, surface `bot` for another bot's message, and Conduit says the bot is answering another bot and sends once it finishes. Other queued work answers surface `gateway`, which reads as another Hermes window (it's a platform message or a job Hermes runs there), and is waited for the same way (2026-10-25, #1261; notifier #374).

**Open gaps**
- The offer can't name a bot until the route answers: Hermes' ledger refusal names no owner, so with Take over automatically off the offer reads "another Hermes window" until the tap (#1261).
- A ledger row Hermes marks `unknown` only clears when it's discarded in Hermes; Conduit waits on it like a busy chat, then says to try again (#1261).
- Classic shows a generic error when it can't take over (#1066).
- Desktop isn't told it lost the chat and shows stale history until reopened (needs Hermes, #304).

**Checked:** 2026-10-25, #1261.

## Ending a call and what gets saved

What happens to a call's words, its jobs and Hermes' memory when it ends.

**Siblings:** a call joined to a chat · a call on its own · a Bot Chat call ·
Classic in a chat it created · Watch calls · CarPlay calls · calls from
Hermes · Resume Call · memory at call end (notifier)

**Code**
- Recording and saving: `Conduit/Voice/VoiceHistory.swift` (VoiceTranscriptRecorder, VoiceTranscriptSaveRequest, VoiceCallChatLink, VoiceTranscriptOutbox, VoiceCallCheckpoint)
- In the app: `Conduit/Services/AppState.swift` (chatCallReconnectWindow, isArchivedVoiceChat, saveWatchVoiceCall, checkpointVoiceCall)
- The call's card in its chat: `Conduit/Views/VoiceChatCallTranscriptSheet.swift`
- Watch: `Conduit/Watch/WatchDirectBroker.swift`, `ConduitWatch/WatchDirectCallModel.swift` (trimTranscript), `ConduitWatch/WatchBridgeCallModel.swift` (trimTranscript), `Shared/WatchVoice/WatchVoiceWire.swift` (DirectTranscript)
- Notifier: `notifier/dashboard/plugin_api.py` (/voice/sessions, /voice/chat-calls, /voice/archive), `notifier/voice_archive.py`
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (`AppState.beginVoiceTranscriptBackgroundTask`, the Watch broker's revoke and late revoke)

**Rulings**
- A call's turns go to the host only when the call ends; saving mid-call stalled Gemini (2026-10-01, #281).
- While a call runs its unsaved turns are kept in the on-device outbox, within 10 seconds of a turn settling and on a 15-second timer, so a call the app loses mid-way is saved later. A checkpoint with nothing new (no turn, job or chat change) writes nothing, and a call cut short is measured to its last checkpoint (2026-10-24, #1220, from #1002). Gemini, Qwen, Grok, GPT-Live and Local Live share this path; Classic saves in its own chat, and the Watch saves once at the end.
- A saved call keeps the session source "desktop"; its voice tags live in their own meta key, since a session's source picks the agent's toolsets (2026-09-30).
- A call joined to a chat is kept with the chat, not in a second session, and a reconnect within 120 seconds continues the same call (2026-10-13, #574, notifier #98). So is a call that took its first request's chat: that chat is the call's, not one of its jobs, and Resume Call goes back to it (2026-10-25, #1252). A Watch call has no attached chat on the phone, so it is still saved as its own.
- A call that stands alone, and a chat a Classic call created, are archived when the call ends; a typed turn brings them back (2026-10-22, #1127, notifier #295).
- Ending a call runs Hermes' session-end hooks and memory commit; a call kept with its chat writes memory under the chat (2026-10-06, notifier #46; 2026-10-13, notifier #98).
- A call's turns stay in memory until the host has them; each capture starts after the last line it took, and rescans only when the engine changed a line before it (2026-10-24, #1222, from #1004).
- A Watch call, in every voice mode, keeps only the newest 40 KB of its transcript while it runs, the most its saved call can carry. Lines still in use (an open line, the user turn a tool call answers) and a single newest turn over 40 KB are kept whole; the saved call clips them (2026-10-24, #1221).

**Open gaps**
- None known.

**Checked:** 2026-10-26, #1247 (the closing transcript save and the Watch broker's revokes keep Conduit running through BackgroundTaskHold); 2026-10-25, at #1252, for a call kept with its first request's chat; Qwen joins the shared save path (`qwen-live` history), at #1182, carried in #1235; 2026-10-24, at #1222 (capture cursor); at #1221, for the Watch's transcript tail; at 78f21da; at #1191: a saved screen turn cut at the plugin's limit keeps its last line unless it can be half a fence (#926 review); at #1220: quiet checkpoints, and a saved turn's cut closes a long fence with one as long, within the plugin's limit.

## The user's words in a call's transcript

How each voice mode turns the provider's transcription of what the user said
into one line per utterance, on screen and in the saved call.

**Siblings:** Gemini Live · Qwen Live · Grok Live · GPT-Live · Local Live ·
Classic (speech server) · Watch calls · CarPlay · a call from Hermes · the
saved transcript (see Ending a call and what gets saved)

**Code**
- Gemini and Qwen: `Shared/GeminiLive/GeminiLiveProtocol.swift` (inputTranscription), `Shared/GeminiLive/QwenLiveSocket.swift` (maps Qwen's one completed transcript per item)
- Grok: `Shared/GrokLive/GrokLiveProtocol.swift` (InputTranscriptStage), `Shared/GrokLive/GrokLiveSession.swift` (pendingInput, finishInput); the phone's calls, CarPlay and calls from Hermes build it in `Conduit/Services/AppState.swift`, and the Watch runs the same session (`ConduitWatch/WatchDirectCallModel.swift`)
- Local Live: `Shared/LocalLive/LocalLiveSession.swift`, decoding with Grok's protocol
- GPT-Live: `Conduit/Voice/GPTLive/GPTLiveProtocol.swift` (inputTranscript deltas, the turn assembler)
- Classic: `Conduit/Voice/SpeechServerTranscription.swift`
- Shared controller: `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift` (appends each piece to the open user line)
- Tests: `ConduitTests/GrokLiveVoiceTests.swift`

**Rulings**
- What the controller gets is appended, never replaced, so a mode hands on either deltas (Gemini, GPT-Live) or each utterance once, whole (Qwen, Grok, Local Live).
- Grok: xAI sends `conversation.item.input_audio_transcription.completed` several times per item, drafts with `status` `in_progress` that rewrite each other, then one `completed`, before the reply's transcript. Only the completed one is kept; drafts are never appended. An item that never gets one keeps its newest draft when the next item starts, the connection is replaced, or the call ends or fails. A snapshot with no status goes through once per item, as the Realtime protocol sends it; with no item id either, every time. A draft with no item id is replaced by the next snapshot with none (2026-10-27, #1347, for #1324).
- Local Live drops a snapshot its server marks `in_progress` and keeps the rest (2026-10-27, #1347, for #1324).

**Open gaps**
- None known.

**Checked:** 2026-10-27, #1347.

## The Watch call log

Timings and connection events from Watch calls, never what was said, kept
on the Watch and sent to the iPhone, where the user shares them for a
support question.

**Siblings:** the Watch's batcher and its unsent file · the Watch's own log
file and its Clear button · the iPhone's copy, with Share call log and Clear
Log in Voice settings > Apple Watch · the iPhone's own Watch-call lines
(WatchVoiceLink)

**Code**
- Watch: `ConduitWatch/WatchCallLog.swift`, `ConduitWatch/WatchHomeView.swift` (Clear), `Shared/WatchVoice/WatchCallLogBatch.swift`
- iPhone: `Conduit/Watch/WatchPhoneCallLog.swift`, `Conduit/Watch/WatchVoiceLink.swift` (note), `Conduit/Watch/WatchSettingsSection.swift`

**Rulings**
- Lines travel in batches of up to 50 lines or 32 KB, about 30 seconds after the oldest, and at once around a call's end.
- While WatchConnectivity can't deliver, the waiting lines keep to 600 lines and 300 KB in memory and when the next run restores them, and the unsent file is written again from them once it passes twice that; past the budget the oldest go, and a first `watchLogDropped` line says how many (2026-10-24, #1221).
- The iPhone appends whatever lines arrive, the dropped line included.

**Open gaps**
- None known.

**Checked:** 2026-10-24, at #1221.

## GPT-Live's runtime for the Watch

Watch calls to GPT-Live run WebRTC on the Hermes host, in a helper under a
small Python environment the plugin makes once with aiortc.

**Siblings:** the plugin's prepare and status routes · the Set up row and its
caption in Voice settings > Apple Watch · `engines` in a Watch grant, which
lists GPT-Live only once the runtime is ready · the reason a Watch hears when
it starts GPT-Live without one · the notifier README's Watch audio section

**Code**
- Host: `notifier/dashboard/plugin_api.py` (_WatchAudioRuntime), `notifier/dashboard/watch_audio_helper.py`, `notifier/tests/test_watch_audio.py`
- iPhone: `Conduit/Watch/WatchSettingsSection.swift` (Set up, the runtime's state), `Conduit/Watch/WatchToolGrantClient.swift` (prepareAudio, audioStatus)
- Watch calls: `Conduit/Watch/WatchDirectBroker.swift` (prepareRuntime, the "takes a few minutes" refusal), `Shared/WatchVoice/WatchVoiceWire.swift` (AudioBridge.engines)
- Text: `notifier/README.md` (Watch audio)
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (the Watch broker's bridge start)

**Rulings**
- The plugin never installs into Hermes' own Python: it makes its own environment, with venv and pip from the Python Hermes runs, else uv. A Hermes Python that already has both aiortc and av is used as it is, with Hermes' import path.
- The environment is made without Hermes' PYTHONPATH and pip runs isolated, so it gets its own copy of every package aiortc needs, even ones Hermes already has. The helper runs isolated in that environment and can't see Hermes' packages (2026-10-25, #1254, notifier #370).
- The environment counts as ready only once its marker names the plugin's aiortc pin; a failed prepare writes none, so the next Set up makes it again.

**Open gaps**
- None known.

**Checked:** 2026-10-26, #1247 (the Watch broker's bridge start keeps Conduit running through BackgroundTaskHold); 2026-10-25, at #1254.

## A Watch call with no network

watchOS gives a Watch call's live socket ("low-level networking") a route
apart from the Watch's ordinary internet, so a Watch that browses fine
through the iPhone can still have every socket refused with -1009 (#1346).

**Siblings:** GPT-Live (the host bridge) · Gemini and Qwen (their own
socket) · Grok and Local Live (the host bridge) · a call from Hermes answered
on the Watch, which runs the same calls · the end message · the call log's
lines · phone, CarPlay and CallKit calls, which reconnect on the iPhone's own
network (Reconnecting to Hermes)

**Code**
- Shared rule: `Shared/WatchVoice/WatchNoNetwork.swift`, tests in `ConduitTests/WatchAudioBridgeTests.swift`
- GPT-Live: `ConduitWatch/WatchBridgeCallModel.swift` (socketEvent, offlineRefusals in the call's end line)
- Gemini, Qwen, Grok, Local Live: `ConduitWatch/WatchDirectCallModel.swift` (endIfNoNetwork, `directNoNetwork`)
- The message: `ConduitWatch/WatchVoiceCall.swift` (WatchCallEnd.noNetwork)

**Rulings**
- A call none of whose sockets has opened ends on the second socket refused for no network (-1009, or data not allowed or roaming off), saying the Watch couldn't get a network connection and to keep the iPhone nearby with Bluetooth on or join Wi-Fi on the Watch. The first refusal is retried, since the route can come up just after the audio session activates. Once any socket has opened, a drop is the call's to rejoin as before (2026-10-27, #1349, for #1346).

**Open gaps**
- There's no iPhone-carried audio route to fall back on: the first Watch design carried audio through the iPhone and stopped whenever it locked or Conduit was suspended (designs/apple-watch-voice-direct.md).

**Checked:** 2026-10-27, #1349.

## Calls from Hermes

Hermes rings the user (a job is done, it waits on an answer, a scheduled
check), and the call has to ring, start and talk everywhere it can be
answered.

**Siblings:** CallKit on the phone (unlocked, locked, in another app) ·
CarPlay · the Apple Watch (every voice, Local Live included) · each voice mode that answers (Classic, Gemini,
Qwen, Grok, GPT-Live, Local Live agent mode; Local Live otherwise opens Classic) · the missed-call notification ·
Bot Chat calls · the call trace · the notifier's call tool and skill ·
Pulse (it may call only once the user opts in)

**Code**
- Ringing and answering: `Conduit/Voice/HermesNativeCalls.swift` (receive, stopsWatchRing, startWatchCall), `Conduit/Voice/HermesCalls.swift`, `Conduit/Services/AppState+HermesCalls.swift` (answerHermesCall, hermesCallAudioActivated), `Conduit/Services/AppState.swift` (openVoiceConversation, usesLocalLiveAgent: which voice a call opens)
- Caller name: `Shared/WatchVoice/HermesRing.swift` (HermesCallerName)
- Trace: `Conduit/Voice/HermesCallTrace.swift`
- CarPlay: `Conduit/CarPlay/CarPlayVoiceCoordinator.swift`
- Watch: `ConduitWatch/HermesWatchCalls.swift` (followPhone, phoneCallMuted, leavePhone), `Conduit/Watch/WatchVoiceLink.swift` (startAnsweredCall), `Shared/WatchVoice/WatchCallVoices.swift` (rings), `Conduit/Watch/WatchDirectBroker.swift` (prepareLocalLive)
- Answered on the Watch, kept on the iPhone's headset: `Conduit/Voice/HermesNativeCalls.swift` (keepsWatchAnswer, keepFromWatch, startedOnWatch, watchControlChanged, muteOnWatch, inAppMuteChanged, endOnWatch), `Conduit/Services/AppState+HermesCalls.swift` (nativeCallVoiceMuted), `Shared/WatchVoice/HermesRing.swift` (HermesRingControl), `ConduitWatch/WatchVoiceCall.swift` (onPhone), `ConduitWatch/WatchCallView.swift`, `ConduitWatch/WatchDirectCallModel.swift` and `ConduitWatch/WatchBridgeCallModel.swift` (callOnPhone), `Shared/WatchVoice/WatchVoiceWire.swift` (callOnPhone, callsToken's phoneHeadset), `Conduit/Watch/WatchDirectBroker.swift` (handle: a kept call's start gets callOnPhone), `Conduit/Watch/WatchVoiceLink.swift` (callsToken: phoneHeadset), `notifier/relay/src/rings.mjs` (setControl, readControl, adopt)
- Settings: `Conduit/Views/HermesCallSettingsViews.swift`
- Notifier: `notifier/call_tool.py`, `notifier/calls.py` (_deliver_waited: the wait at a turn's end; _wait_at_exit: the exit's wait for retries), `notifier/client.py` (_drain_at_exit: the fallback push those retries queue), `notifier/calls_store.py`, `notifier/call_watches.py`, `notifier/skills/calling-the-user/SKILL.md`, `notifier/relay/src/rings.mjs`
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (HermesNativeCalls' settleRing, startWatchCall, keepFromWatch, muteOnWatch, endOnWatch)

**Rulings**
- Answering is the only tap: the call opens its chat and starts talking by itself (2026-10-10, #508).
- A declined or missed call is told to Hermes in that chat's next turn, with no second ring (2026-10-10, #518, notifier #78).
- Hermes speaks first on a call it made (2026-10-11, #546, notifier #89).
- The call screen names the calling profile; the main profile goes by its Conduit name (2026-10-11, #541). A bot goes by its name as the Bots list shows it (the push's `profile_name`), else its capitalized id; a main profile never named in Conduit (or named "Hermes", which reads the same) goes by its bot's name rather than "Hermes" (Eric 2026-10-25, #1257, notifier #372).
- A call about an approval or question is briefed from the chat's card, not the push's short reason, and answered by voice everywhere it can be (see "Hermes is waiting on you"; 2026-10-24, #1194, notifier #343).
- A Watch that answers starts the call through the relay, since its link to the iPhone is down under the call screen (2026-10-11, #526, notifier #82).
- Answered on the Watch while the iPhone has a headset on (AirPods, wired), the call stays on the iPhone and plays there, whatever the Watch's voice: the iPhone answers its own ring with its own voice mode, and the Watch's call screen keeps Mute and End, shared through the relay's ring control. Every mute reaches the other device: CallKit's on either call screen, and Conduit's own (the call screen's Mute, the minimised bar, Classic's paused microphone). A relay restart mid-call loses nothing: each device writes its state again and reads on, and a change made while the relay was down is retried. With no headset on the iPhone, or a relay older than 0.17, the Watch takes it as before (Eric 2026-10-24, #1225, notifier #354).
- In the car, CarPlay rings and the Watch stays quiet (2026-10-14, #602).
- A call muted in CallKit before its voice is running starts muted in every voice: classic voice since #558, the live modes since #1378 (their controllers' `startsMuted`, from AppState's hermesCallStartsMuted; GPT-Live hands it to GPTLiveSession so the WebRTC track is created disabled).
- In Classic Voice, unmuting after a reply finished while muted opens a new recording window for the next utterance, for both incoming Hermes calls and calls placed from Conduit.
- On a profile set to Local Live in agent mode, a call from Hermes opens Local Live, and its fast model says why Hermes called; on Classic's hands-free option it opens Classic, which says it. Since #1194 the call asked for Local Live but the voice start still turned it into Classic (2026-10-27, #1378, from #1376).
- A call from a cron job rings like one from a chat. Hermes runs a restart-safe cron job in a worker process that exits right after the turn, so the turn's end waits for the call request to reach the relay, up to 3 seconds (the failed turn's alert call and held calls swept then too, all in one wait), and the worker's exit then waits up to 10 more for its retries, and up to 3 after that for the usual push they fall back to (2026-10-26, notifier #389, issue #388).

**Open gaps**
- A sealed push carries no profile to the Watch, so its call screen says "Hermes" (#541).
- The first push after install, before the first status read, can still switch dashboards, and missed-call outcomes are keyed by the pushed dashboard id (#1096).

**Checked:** 2026-10-27, #1378 (a call on Local Live in agent mode opens Local Live, on the phone and in CarPlay); 2026-10-26, #1291 (a call from a cron job's worker waits for the relay before the worker exits, notifier #389, issue #388); 2026-10-26, #1247 (the ring's settle and a Watch answer's start, keep, mute and end keep Conduit running through BackgroundTaskHold); 2026-10-25, #1257 (the caller's name from `profile_name` on the phone, the Watch and the missed call); Qwen among the modes that answer, and its mute on a call kept on the iPhone's headset (nativeCallVoiceMuted), at #1182, carried in #1235; 2026-10-24, #1225: a call answered on the Watch stays on the iPhone's headset (#1204); at #1194.

## Audio route, Speaker and mute

Where the voice comes out, who owns the audio session, and what mutes what.

**Siblings:** Classic · Gemini, Qwen, Grok and Local Live (default and
echo-cancelling audio) · GPT-Live (WebRTC) · calls from Hermes (CallKit's
Speaker button) · CarPlay · AirPods and Bluetooth · Read Aloud · the call
screen's Mute and Silence · the minimised call bar · a Watch-answered call
kept on the iPhone's headset (the Watch's Mute and End) · Place calls as
phone calls (LAA fork: a conversation placed as a CallKit call — the
system's call screen, its Mute and End — the call screens' own Speaker
button and the proximity sensor where CallKit isn't placing the call, the
Voice settings toggle and its caption)

**Code**
- Session owner: `Conduit/Voice/VoiceAudioSessionCoordinator.swift` (ensureConversationSpeaker, isNativeCallAudioActive, placedCallRequiresActivation, conversationConfiguration, setConversationSpeaker), `Conduit/Voice/VoiceAudioSessionConfiguration.swift`
- Place calls as phone calls (LAA fork): `Conduit/Voice/VoicePlacedCalls.swift` (VoicePlacedCalls, prepareForVoiceStart, voiceStartFailed, PlacedCallBridge), `Conduit/Voice/HermesNativeCalls.swift` (placeCall, requestPlacedCallEnd, placedCallEndStep, the CXStartCallAction, CXEndCallAction and CXSetMutedCallAction delegates, callKitAvailable), `Conduit/Voice/VoiceTypes.swift` (VoicePhoneCalls), `Conduit/Views/RootView.swift` (PlacedCallBridge), `Conduit/Services/AppState.swift` (openVoiceConversation's prepareForVoiceStart, notePlacedCallVoiceStartFailed, isPhoneVoiceCallRunning, voiceCallRunsElsewhere), `Conduit/Services/AppState+HermesCalls.swift` (setPlacedPhoneCallActive, isCallKitCallAnswered)
- Where CallKit isn't placing the call (LAA fork): `Conduit/Views/EarpieceCallControls.swift` (LiveVoiceCallSpeakerButton, EarpieceCallProximity), `Conduit/Views/VoiceConversationSheet.swift` (v2Controls), `Conduit/Views/VoiceSettingsView.swift` (conversationSection)
- Playback: `Conduit/Voice/AVSpeechPlaybackService.swift` (resumeOnFreshEngine), `Conduit/Voice/VoiceAudioEngineRecovery.swift`
- Live audio: `Conduit/Voice/GPTLive/GPTLiveAudioLink.swift`, `Conduit/Voice/GPTLive/GPTLivePeer.swift` (first-capture authorization), `Conduit/Voice/GeminiLive/LiveVoiceEchoCancellingAudio.swift`, `Conduit/Voice/EchoCancellingVoiceConversationAudio.swift`, `Conduit/Services/WidgetLaunchCoordinator.swift` (first-capture authorization)
- Mute and Silence: `Conduit/Views/LiveVoiceCallSheet.swift`, `Conduit/Views/MinimisedLiveVoiceBar.swift`, `Conduit/Voice/HeadsetMicrophoneMute.swift`
- A Watch answer kept on the iPhone's headset: `Conduit/Voice/HermesNativeCalls.swift` (keepsWatchAnswer, muteOnWatch, inAppMuteChanged), `Conduit/Services/AppState+HermesCalls.swift` (nativeCallVoiceMuted), `ConduitWatch/HermesWatchCalls.swift` (phoneCallMuted)
- Read Aloud: `Conduit/Voice/MessageReadAloudController.swift`, `Conduit/Views/ReadAloudPlayerBar.swift`
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (HermesNativeCalls' muteOnWatch)

**Rulings**
- During a CallKit call — one from Hermes, or one the user places (LAA fork) — CallKit owns the audio session: Conduit never deactivates or re-activates it, so the Speaker button stays true (2026-10-21, #1093; 2026-10-23, #1148; LAA 2026-10-29).
- A conversation's replies move from the earpiece to the speaker, never during a CallKit call (2026-10-19, #943). LAA fork: with Place calls as phone calls on (the fork's default), a conversation the user starts on the phone is placed as a CallKit outgoing call, on the provider calls from Hermes already use: it plays from the earpiece, only the system call screen's Speaker button moves it, and the system's Mute and End act on the conversation (LAA 2026-10-29).
- LAA fork: the call is placed before the conversation's audio starts, and the conversation opens only once `didActivate` gave the call its audio. If activation does not arrive within 2 s, the call ends and the conversation does not start. If that activation is withdrawn before the first audio starts, an attempt to start it is cancelled and ends the call; a later activation cannot authorize the earlier start. A conversation that never runs — a refused microphone, an engine that couldn't start — ends its call (`voiceStartFailed`, and the phone's `isPhoneVoiceCallRunning`, which excludes a failed minimised call; one the call's own audio took keeps it, since CallKit hands the audio back), and a conversation that begins while the last call is still ending gets its own call when it's gone (LAA 2026-10-29). Where CallKit isn't placing the call, the conversation plays from the earpiece with the call screen's own Speaker button and the proximity sensor, the choice survives the classic turns' deactivations, and the next call starts on the earpiece again (LAA 2026-10-28, kept as the fallback).
- While a Classic phone launch is being prepared or waiting for CallKit audio, a second phone launch cannot take its session. An ended or replaced session cannot be presented by the waiting launch.
- Silence mutes the assistant's voice apart from the microphone; its speech is dropped, not held, and job news waits for unmute (2026-10-09, #488).
- An alarm or phone call pauses a live call, which comes back when the audio does (2026-10-04, #380).
- A call from Hermes answered on the Watch plays on the iPhone's headset when one is on there (AirPods, wired, never the car's); the Watch's Mute and End control it like a phone call's, and a mute from any of Conduit's own controls reaches the Watch (Eric 2026-10-24, #1225).

**Open gaps**
- Silence isn't on CarPlay or the minimised bar (#488).
- LAA fork: the call screen's own Speaker button (where CallKit isn't placing the call) isn't on the V1 classic sheet, the minimised bar or the Watch. A conversation CarPlay or the Watch runs isn't placed as a call, and neither is one started with CarPlay connected: their own screens run those. What the system's call screen does on a device — the Dynamic Island, the route indicator, a placed call's behaviour over CarPlay or Bluetooth — isn't established by the mocked tests.
- LAA fork: a call placed here is not listed in the phone's Recents. The one shared provider leaves `includesCallsInRecents` off: tapping a Recents entry would have to start the same call again, which needs an `INStartCallIntent` handler (SiriKit intents), and the provider also rings calls from Hermes, which can't be called back from the Phone app. Enabling it for placed calls alone isn't possible on one provider.
- Classic still ends with "Audio was interrupted." when an alarm or phone call takes the audio, where live calls pause; only CarPlay and calls from Hermes restart it (#380, #1155).

**Checked:** 2026-10-29, LAA fork laa/callkit-outgoing (a conversation the user starts is placed as a CallKit call; the earpiece Speaker button and proximity sensor stay as the fallback); 2026-10-28, LAA fork laa/earpiece-calls; 2026-10-26, #1247 (a mute reaching the Watch keeps Conduit running through BackgroundTaskHold); 2026-10-25, Qwen in the siblings, and its mute reaching the Watch, at #1182, carried in #1235; 2026-10-24, #1225: the Watch's Mute and End for a call kept on the iPhone's headset; seeded from main at 64d53c3.

## Talking over Hermes

Speaking while Hermes talks or thinks: barge-in, talk-over, steering, push to
talk, and how long the microphone waits.

**Siblings:** Classic (phone, CarPlay, locked phone) · Gemini Live · Qwen
Live · Grok Live · GPT-Live · Local Live · Watch calls · headset, speaker and car routes ·
push to talk · Continuous Conversation · the Action, headset and CarPlay
buttons · the Interrupt button, CarPlay's Stop and the Watch orb · the
notifier's Local Live read-back relay (phone socket and Watch bridge) · docs/VOICE_SETTINGS.md and
docs/OWN_VOICE_SERVER.md · the notifier's README (read-back)

| Mode | On a headset | On the speaker or in the car |
|---|---|---|
| Classic | talk-over starts a new turn; speech while Hermes thinks, or over its acknowledgement, steers | the same, with "Talk over it on the speaker" on |
| Gemini, Qwen, Grok, Local Live | barge-in | barge-in with "Talk over it on the speaker" on |
| GPT-Live | barge-in (WebRTC cancels the echo) | barge-in |

**Code**
- Routes: `Conduit/Voice/VoiceBargeInRoutePolicy.swift`
- Classic: `Conduit/Voice/VoiceConversationController.swift` (isTalkOverAvailable, isSteerAvailable, isAcknowledgementSteerable, beginPushToTalk), `Conduit/Voice/VoiceSpeechDetector.swift`, `Conduit/Voice/EchoCancellingVoiceConversationAudio.swift`
- Live modes: `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift`, `Conduit/Voice/GeminiLive/LiveVoiceEchoCancellingAudio.swift`, `Conduit/Voice/GPTLive/GPTLiveConversationController.swift`
- Interrupt: `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift` (interruptSpeaking), `Shared/GeminiLive/GeminiLiveSessionControlling.swift` (cancelResponse), `Shared/LocalLive/LocalLiveSession.swift` (cancelResponse), `Shared/LocalLive/LocalLiveProtocol.swift` (responseCancel), `ConduitWatch/WatchDirectCallModel.swift` (tapOrb), `notifier/dashboard/plugin_api.py` (_LocalLiveReadBack.from_client, _stop; the phone's socket and the Watch's bridge both run it)
- Push to talk surfaces: `Conduit/Services/AppState.swift` (pushToTalkSurfaceAvailable)
- Settings: `Conduit/Views/VoiceSettingsView.swift`, `Conduit/Views/GeminiLiveViews.swift`, `Conduit/Views/GrokLiveViews.swift`

**Rulings**
- In Classic, talking over a spoken reply stops it and starts a new turn; speech while Hermes thinks steers it (2026-10-04, #391). Hermes' acknowledgement while it works isn't the reply: talking over it, Interrupt, CarPlay's Stop or a push to talk press stops it and steers the running turn (2026-10-27, #1390).
- Talking over on the speaker is opt-in, "Talk over it on the speaker", off by default, one setting shared by Qwen, Gemini, Grok and Classic, which each mode's caption says (2026-10-03, #351; Classic 2026-10-04, #393; Qwen 2026-10-25, #1182).
- Push to talk is per profile and off by default. While held no silence timer runs; a press while Hermes speaks interrupts, while it thinks steers. CarPlay and calls from Hermes stay hands-free (2026-10-22, #1106).
- Interrupt (CarPlay's Stop and the Watch orb too) stops what plays on the device. In Local Live (the phone's Interrupt, CarPlay's Stop and the Watch orb) it also sends the speech server `response.cancel`, which the read-back relay passes on even when no sentence is in progress, so a server that shuts its own microphone while its reply plays listens again; nothing is guessed from the audio, and background jobs go on. Gemini, Grok and Qwen stop only what plays here: their servers hear the user over the reply and keep no gate (2026-10-27, #1331, notifier #404, from #1325).
- With Continuous Conversation on, the default, Classic keeps listening through silence instead of pausing the microphone (2026-10-10, #520).

**Open gaps**
- Push to talk is Classic only: not the live modes, the Watch, or the Action, headset and CarPlay buttons (#1106).

**Checked:** 2026-10-27, #1390 (Classic: cutting Hermes' acknowledgement short steers); 2026-10-27, #1378 (CarPlay's Stop on Local Live tells the server too); 2026-10-27, #1331 (Interrupt tells a Local Live server, #1325); 2026-10-25, Qwen in the siblings, the table and the shared caption, at #1182, carried in #1235; 2026-10-23, seeded from main at 64d53c3.

## Qwen direct voice

A live call on Alibaba Cloud's Qwen realtime model, from the phone or the
Watch, with temporary credentials the notifier mints.

**Siblings:** phone direct voice · Watch direct voice · CarPlay · incoming
Hermes calls · tools and jobs · consent · saved transcripts · notifier tokens

**Code**
- Adapter: `Shared/GeminiLive/QwenLiveSocket.swift`, `Shared/GeminiLive/GeminiLiveSession.swift`
- Credentials: `Shared/GeminiLive/GeminiLiveToken.swift`, `Conduit/Voice/GeminiLive/GeminiLiveTokenClient.swift`
- Watch wire: `Shared/WatchVoice/WatchDirectWire.swift`, `Shared/WatchVoice/WatchVoiceWire.swift`
- Provider setup: `docs/QWEN_LIVE.md`; notifier: `notifier/dashboard/plugin_api.py`
- Plugin capability inventory: `Conduit/Views/ConduitPluginViews.swift` (separate Gemini/Qwen feature entries)
- Lifecycle/recovery: `Conduit/Watch/WatchDirectBroker.swift` (directToken, tokenRefusalAfterMint), `ConduitWatch/WatchDirectCallModel.swift`, `Conduit/CarPlay/CarPlayVoiceCoordinator.swift`
- Watch relay token: `Shared/WatchVoice/WatchToolRelayClient.swift` (keeps `qwen_live_token` beside `live_token`), tests in `ConduitTests/WatchVoiceWireTests.swift`
- Which provider runs: `Conduit/Services/AppState.swift` (configuredLiveVoiceEngine, isQwenLiveEnabled, resumeVoiceCall, adoptSyncedVoicePreferences); what models read: `Conduit/Services/AppState+AgentSettings.swift` (voice.mode, voice.qwen.*, voice.live.save_calls)
- Phone entry, shared settings and captions: `Conduit/Services/AppState.swift`, `Conduit/Views/AuxiliaryViews.swift`, `Conduit/Views/GeminiLiveViews.swift`, `Conduit/Views/VoiceChatCallTranscriptSheet.swift`
- Picker/setup identity: `Conduit/Voice/VoiceModeChoice.swift`, `Conduit/Views/VoiceSettingsView.swift`, `Conduit/Voice/VoiceSetupIssue.swift`
- Saved-call preferences/identity: `Conduit/Voice/VoiceTypes.swift`, `Conduit/Voice/VoiceHistory.swift`
- Watch transport and diagnostics: `ConduitWatch/WatchGeminiSocket.swift`
- Watch capability compatibility tests: `ConduitTests/HermesCallsTests.swift` (legacy plugins, Qwen-only and concurrent providers)
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (the Watch broker's directToken)

**Rulings**
- Gemini and Qwen are independent picker entries, concurrently configurable on
  the host, with separate preferences, consent, data permissions and saved
  call identity. Shared controllers/adapters must not combine their product
  identities (2026-10-24, maintainer request on #1182).
- Both providers connect directly from the device. Watch starts explicitly
  name the provider; reconnect grants authorize the selected token tool only,
  and a token minted after the call ended or its provider's consent was
  withdrawn never reaches the Watch (Gemini too).
- With both providers' flags on (a synced blob merged across devices), Gemini
  wins everywhere: normal routing, a resumed call, CarPlay and voice.mode.
- Qwen voice can be selected on the phone independently of Gemini, with the
  host's configured voice as fallback. Qwen uses Hermes search functions.
- Hermes reads and changes Qwen's lookups, memory and personality
  (voice.qwen.*) as it does the other providers'. The Qwen voice is a typed
  name, and the settings Hermes sees have no free-text kind, so it stays
  phone-only (#1235 review).
- Qwen inherits job approvals/questions, follow-up steering, quiet job-result
  delivery, barge-in, the audio routes, bounded socket sends and calls from
  Hermes through the shared direct-call controller/tool bridge, and is named
  in those entries ("Hermes is waiting on you", "Voice follow-ups", "Job
  results during calls", "Tools and consent in calls", "Calls from Hermes",
  "Audio route, Speaker and mute", "Talking over Hermes", "Live-call sends on
  a slow connection"), which apply to Qwen as to Gemini. Provider consent and
  history stay separate.

**Open gaps**
- Real credentials, entitlement, voice availability and Watch background
  behavior need device testing; mocked tests cannot establish them.
- A screen question on a Qwen profile falls back to Classic voice:
  `Conduit/Services/AppState+ScreenQuestion.swift` (ScreenQuestionVoiceRouting.liveEngines)
  lists GPT-Live, Gemini and Grok only, until Qwen is device-tested there.

**Checked:** 2026-10-26, #1247 (the Watch broker's token answers keep Conduit running through BackgroundTaskHold); 2026-10-25, voice.qwen.* and save_calls naming Qwen, the Watch's qwen_live_token, a token minted after consent was withdrawn, provider precedence and the screen-question gap, at #1182, carried in #1235; 2026-10-24, #1182: independent provider routes and regression tests.

## Texting someone for the user

Hermes writes a text for someone ("text my wife her flight landed") and
puts it on a contact card; Send text opens Messages with the number and
the text filled in, and the user taps Send there.

**Siblings:** typed chats (conduit_show) · the call screen (Gemini, Grok and
Local Live show_on_screen, and Classic through Hermes) · GPT-Live · the saved
call transcript · group rooms · the Watch · CarPlay · an iPad without
Messages · what conduit_show, conduit_contacts and the voice contacts tool
tell models · Settings > Contacts' caption

**Code**
- Card and Send text: `Conduit/Cards/RichMediaCard.swift` (RichPerson.message), `Conduit/Cards/RichMediaCardViews.swift` (RichPersonRow, RichTextComposeSheet)
- Schema: `Conduit/Cards/card-schema.json`, `Conduit/Cards/RichCardSchema.swift`; feature "text-drafts" in `Conduit/Services/PresentedScreens.swift`
- Live models' show_on_screen text: `Conduit/Voice/GeminiLive/GeminiLiveToolBridge.swift`
- Notifier: `notifier/cards/card-schema.json` (people[].message), `notifier/card_schema.py`, `notifier/show_tool.py` (TEXT_DRAFTS_FEATURE), `notifier/phone_tool.py` (CONTACTS_SCHEMA, VOICE_CONTACTS_DESCRIPTION)

**Rulings**
- Nothing is sent for the user: Messages opens filled in and only their tap sends it, so models say it's ready, never that it was sent (2026-10-23, #1159).
- A text needs the person's phone; one without is dropped (2026-10-23, #1159).
- A Conduit that doesn't say "text-drafts" gets the card without the text, and Hermes hears to put the text in its reply (2026-10-23, #1159).

**Open gaps**
- No queued send for when the user isn't looking: CarPlay and the Watch show no card, and a locked phone waits for the user to open the chat (#1159).
- GPT-Live can't put the card on the call screen itself; it asks Hermes (#366).
- Group rooms draw no cards, so no Send text there.
- Line breaks in the text become spaces, as in every card's text.
- Hermes doesn't hear whether the user sent or cancelled it.

**Checked:** 2026-10-23, at #1174.

## Message row actions

The controls on a message: the row under a reply, its long-press and
selection menus, and the same actions in the other chat surfaces.

**Siblings:** chats, project chats and Bot Chat (one row view) · group rooms ·
the selection menu · the long-press menu · VoiceOver labels · pinned replies
(the bar, and the sheet from the chat and from the Chats list)

**Code**
- Reply row: `Conduit/Views/ChatView.swift` (AssistantMessageActions, ReadAloudButton, AssistantMessageMoreMenu), `Conduit/Views/Components/MessageReactionViews.swift` (MessageReactButton)
- Selection and long-press menus: `Conduit/Views/Components/SelectableTextView.swift`
- Group rooms: `Conduit/Views/GroupChatView.swift` (GroupMessageCopyButton, GroupMessageQuoteButton, GroupReadAloudButton)
- Pins: `Conduit/Views/PinnedReplyViews.swift`, `Conduit/Models/PinnedReplies.swift` (overview), `Conduit/Services/AppState+PinnedReplies.swift`, `Conduit/Services/AppState.swift` (deleteBot, forgetBotChatPinnedReplies), the sheet's Chats-list entry points in `Conduit/Views/SidebarView.swift` and `Conduit/Views/V2/V2ChatsView.swift` (showPinnedReplies)
- Read Aloud: `Conduit/Voice/MessageReadAloudController.swift`, `Conduit/Views/ReadAloudPlayerBar.swift`
- Branch (the ⋯ menu, /branch and /fork): `Conduit/Services/AppState.swift` (branchFromAssistantMessage), `Conduit/Services/HermesClient.swift` (branchSession); tests in `ConduitTests/AppStateChatResumeTests.swift`

**Rulings**
- A reply's row is React, Copy, Read aloud and ⋯ (Quote, Branch, Pin reply, and Show thinking when the run above it has thinking that Settings keeps for On request (see Steps in a turn)); no more icons of their own under messages (2026-10-23, #1156; 2026-10-25, #1243).
- Pin lives in the long-press and selection menus, not the row: Pin for a passage, Pin reply for the whole reply (2026-10-20, #982 and #1097; 2026-10-23, #1156).
- A branch opens by the stored id `session.create` names, and by its runtime id only when Hermes names none: Hermes' `session.resume` finds sessions only by stored id or title, so the runtime id is "session not found" (2026-10-27, issue 1400, #1402).
- Double-tap and long-press on text stay text selection; reactions come from React or a reaction chip (2026-10-07, #437).
- Read Aloud has no estimated follow-along highlight; only exact word timings from Hermes would bring it back (2026-10-19, #923).
- A quoted reply travels in the message text, since Hermes has no field for hidden context (2026-10-04, #387).
- Deleting a bot drops its Bot Chat pins under every profile, not only the one in use (#982 follow-up, #1191).
- The Pinned replies sheet opened from a chat starts on This chat, with All chats a tap away and that chat's section first; the filter shows while this chat and another both have pins, and once shown stays until the sheet closes, so unpinning this chat's last pin leaves This chat empty. Opened from the Chats list it lists every chat by latest pin (2026-10-25, issue 1267, #1269).

**Open gaps**
- Group rooms still show Copy, Quote and Read aloud as three icons, with no React and no ⋯ (#1156).

**Checked:** 2026-10-27, #1402 (Branch opens the new chat by its stored id; the row, menus and pins needed no change); 2026-10-26, #1311 (a drawn reply's text view is laid out as it mounts; selection and long-press menus unchanged); #1282 (carrying the ⋯'s Show thinking from #1243); the pinned replies sheet's This chat / All chats filter at #1269; 2026-10-24, pins at 78f21daa plus the #982 follow-ups; a deleted bot's pins at #1191.

## Conduit plugin update

Updating (or installing) the Conduit plugin on the dashboard's host from
Conduit, and telling the user when it's done.

**Siblings:** the update notice over the main screen · Settings > Conduit
plugin (same status rows, Update and Cancel) · the Settings and Chats notice
that opens it · Finish setting up's plugin row · the host-run update on the
notifier (`/self/update`) and its push when it ends · the phone-run steps for
a plugin without it · Pulse's loop, which runs in the dashboard (`notifier/pulse.py`, its lease in `notifier/pulse_store.py`) · the plugin's CHANGELOG.md (What's New) · what the
confirmation and README say about restarts

**Code**
- Updater and state: `Conduit/Services/NotifierPluginUpdate.swift` (NotifierPluginUpdater, NotifierPluginUpdateSlot), `Conduit/Services/AppState+NotifierPluginUpdate.swift` (the run, reconnecting after it, settled outcomes)
- Status and offer: `Conduit/Services/NotifierPluginStatus.swift`, `Conduit/Services/NotifierPluginLatestVersion.swift`, `Conduit/Services/NotifierPluginNoticeChannel.swift`, `Conduit/Services/NotifierPluginChangelog.swift`
- Views: `Conduit/Views/ConduitPluginViews.swift` (NotifierPluginUpdateBanner, NotifierPluginUpdateStatusView, ConduitPluginSettingsDetail), `Conduit/Views/AuxiliaryViews.swift` (NotifierPluginUpdateNotice), `Conduit/Views/V2/V2FinishSetupCard.swift`
- Gateway restart it reuses: `Conduit/Services/GatewayRestart.swift`
- Notifier: `notifier/dashboard/plugin_api.py` (/self/update, /self/restart, /capabilities, finish_self_update_after_restart), `notifier/CHANGELOG.md`, `notifier/channels.yaml`
- Tests: `ConduitTests/GatewayRestartTests+PluginUpdate.swift`, `notifier/tests/test_self_update.py`, `notifier/tests/test_install_scan.py`

**Rulings**
- No automatic updates: restarts are the user's call; the notice offers each version once, and Update runs the whole update (2026-10-13, #582, Eric).
- App Store builds are asked only below the stable floor, TestFlight and Xcode builds for every version on notifier main (2026-10-20, #984; 2026-10-23, #1166, Eric).
- The notice stays until the update truly ends: after the host is done, it shows Reconnecting until Conduit is back, has read the new plugin and the gateway serves, and only then says the plugin is ready. A failure the plugin's report contradicts (the new version runs) reads as ready, not as a silent close (2026-10-24, Eric's report on build 228).
- A gateway restart that takes the dashboard down with it (a service manager restarting both) still finishes the host job: the restarted dashboard marks it done when it loaded the new version (2026-10-24, notifier 0.69.1).
- Every process the update restarts runs the new code at once, Pulse's loop included: a dashboard restarted by its service manager (a new pid) takes Pulse over from the old one without waiting out its lease (2026-10-26, notifier #392, Eric's report on 0.81.1).
- The notice's What's New opens the notes in a sheet, presented by the notes it shows (a sheet item, not a flag); Settings shows the same notes inline in a disclosure (2026-10-25, Eric's report of a blank sheet, #1227).
- Every file the plugin ships passes Hermes' install scan, which reads the whole checkout (the contract tests and the relay included) and refuses a dangerous verdict even with --force: no literal that looks like a token outside test folders (2026-10-27, notifier #418, Eric's host stuck on 0.84.1).

**Open gaps**
- Hermes Desktop's own serve process on the host keeps the old plugin until Desktop restarts; nothing tells the user.
- A dashboard without a fixed basic-auth secret signs Conduit out at every restart; the updater signs in again, but the chat may land on the sign-in screen.

**Checked:** 2026-10-27, at #1350 with notifier #418: Hermes' install scan refused 0.95.0 over upstream/conftest.py's token; the app's update path needed no change; 2026-10-26, at #1293 with notifier #392: the dashboard restart itself needed no change (systemd restarts it with the gateway, elsewhere the update re-execs it); 2026-10-25, Qwen Live's feature row and the qwen-live capability in the update nudge, at #1182, carried in #1235; at #1230 (the phone-run install and update requests wait in the profile config queue, the host-run update doesn't); at #1222; at #1227: the notice's What's New sheet opened blank; Settings' disclosure and the notifier's CHANGELOG.md needed no change.

## Notifications

What a push says, in which language, where tapping it goes, and when it
stays quiet.

**Siblings:** reply (and the notification Hermes writes for it, `conduit_notify`, with its Chat activity row) · approval · question · failed turn · tasks and cron ·
phone changes · missed call · Pulse (pulse.noticed, pulse.brief, pulse.followup, each with
how much it may interrupt, and private ones; app side on the `pulse` branch only, see Pulse) ·
room invites (room.invite; app side on the `linked-rooms` branch only, see Linked Rooms) ·
the Watch (mirrors the iPhone) · Bot Chat ·
the Live Activity's who-line (names a Bot Chat's bot, `Conduit/Services/AppState.swift` turnStarted call) ·
the notification service extension · the relay's plain copy and a push's interruption level ·
Settings > Notifications (Show in notifications: Generic, Chat names, Full previews) · end-to-end encryption (keys, rotation, the
padlock or shield in Settings > Notifications, on the dashboard rows of
Saved Dashboards and the Profiles sheet, and in the Watch's Settings) · the privacy policy (notifier
docs/privacy: what the relay gets for each kind, and what end-to-end encryption seals)

**Code**
- Extension: `ConduitNotificationService/NotificationService.swift`, `ConduitNotificationService/NotificationLocalization.swift` (a private Pulse push's line in the App Language is on the `pulse` branch only, see Pulse)
- LAA Catalyst extension and App Group entitlement: `project-laa.yml`, `scripts/laa/entitlements/HortensiaNotificationService-mac.entitlements`
- Shared copy: `Shared/Notifications/NotificationCopy.swift`, `Shared/NotificationE2E.swift`
- Inline key rotation: `Conduit/Services/NotificationKeyRotation.swift` (the exchange), `Conduit/Services/PushNotificationService.swift` (provisionEncryption, rotateInline, finishInlineRotation: when to rotate, resends and pending rotations)
- App: `Conduit/Services/PushNotificationService.swift` (NotificationDetail and the preferences' `detail`, mirrored to the extension; the relay registration and its updates; a tap's retries, its wait for a call, and the waiting tap kept across a relaunch), `Conduit/ConduitApp.swift` (the route that opens a tap), `Conduit/Services/AppState.swift` (openNotificationTarget, routeBotOwnedNotification, showCallRefusal and clearCallRefusal, callWaitCanEnd), `Conduit/Views/RootView.swift` (callTopBanners: the notice over a call's screen), `Conduit/Services/ChatOnScreen.swift`, `Conduit/Services/AppState+ChatOnScreen.swift`, `Conduit/Services/CronNotifications.swift`, `Conduit/Services/ReplySourceNotifications.swift`
- Missed calls: `Conduit/Voice/HermesCalls.swift`
- The tool's row in a chat's activity: `Conduit/Views/ChatActivityRows.swift` (phoneTools)
- Categories, on the `pulse` branch only, so not in backticks: Conduit/Services/NotificationCategories.swift registers the call and Pulse categories together (each registration replaces the set; the call's category is still defined in HermesCalls.swift), and Conduit/ConduitApp.swift handles Pulse's Quiet for today (see Pulse)
- Settings: `Conduit/Views/AuxiliaryViews.swift` (notificationDetailPicker), `Conduit/Views/SavedDashboardsView.swift` (padlock on dashboard rows, also shown by `Conduit/Views/ProfilePickerSheet.swift`, which reuses `SavedDashboardRowLabel`; worked out by `AppState.notificationsEncryption(of:)` in `Conduit/Services/AppState.swift`)
- Watch padlock: `Conduit/Services/AppState+HermesCalls.swift` (shareWatchCallVoices), `Conduit/ConduitApp.swift` (the `.task`s that re-share the Watch context when the notifications state settles and when the active dashboard changes), `Shared/WatchVoice/WatchCallVoices.swift` (WatchPhoneContext.notificationsEncryption), `ConduitWatch/WatchHomeView.swift` (WatchSettingsView: the label and its footer say quantum-safe when the shield shows)
- Notifier: `notifier/events.py` (push_event, plain_text, media_free, sanitize_decision, sanitize_call, sanitize_room), `notifier/client.py` (enqueue, _drain_at_exit; relay_takes and RELAY_GATED, the events only a relay that lists them gets), `notifier/session_titles.py` (title, bot_name: a Bot Chat's bot name), `notifier/chat_on_screen.py`, `notifier/e2e.py`, `notifier/notify_tool.py` (conduit_notify: the headline a turn's reply push carries), `notifier/relay/src/apns.mjs`, `notifier/relay/src/server.mjs` (notificationFor, genericCopy, shouldDeliver; the gateway's GET /v1/meta; a push's interruption level and relevance score), `notifier/relay/src/store.mjs` (the preferences and their defaults), `notifier/pulse_push.py` (a Pulse push's level and whether it's private)
- Privacy policy: `notifier/docs/privacy/index.html` (what the relay gets for notification delivery, room invites among it, and what end-to-end encryption seals)

**Rulings**
- The LAA Catalyst build includes the notification service extension because encrypted relay payloads need it for readable notification text. Signed Mac delivery still needs an end-to-end check.
- LAA uses Full previews by default and migrates its old notification-detail preference once on first launch of the 2026-11-03 update. Later choices in Settings are preserved. The chat, profile and reply text use the existing encrypted notification route; physical delivery and tap routing still need the installed build.
- Notifications follow the App Language: the extension builds the words from the event's title_label and session_title (2026-10-23, #1158, notifier #326).
- Pushes are titled with the Hermes session title (2026-10-12, notifier #93 and #94).
- How much a push says is Settings > Notifications > Show in notifications: Generic (the upstream default) says only what happened; Chat names adds the chat's title and the profile over the generic body, never Hermes' words, and never a host title Conduit didn't write from `title_label` (it may quote a tool's prompt); Full previews adds the host's text. With either of the last two the subtitle names the profile: its bot's name, else its id, left out for an unnamed `default` profile and when the title already ends with it, ignoring case and surrounding spaces (#1425). A room invite has no chat, so Chat names keeps its generic title and body. The relay's plain copy follows the same levels (`show_chat_names`, relay 0.22; an older relay shows Chat names as Generic). Keeping them off the Lock Screen is iOS's own Show Previews, which the caption points to (2026-10-28, issue #1415, #1416, notifier #436).
- Hermes writes its own notification with `conduit_notify` (a title up to 60 characters, a body up to 300), and it has no push of its own: the turn's reply push carries it as a sealed `headline` instead of the reply's opening, so a turn still sends one push and a silent or muted reply sends none. Only Full previews shows it, as the title over its body, with the chat's title and the profile in the subtitle; Generic and Chat names show the reply's usual copy. A subagent can't write one, Pulse turns keep their own copy, and the relay's plain copy never gets it (redaction drops it). It belongs to the turn that wrote it: the turn's end drops it, so a turn that ends with no reply never lends it to the next (2026-10-28, Eric chose to build it, issue #1415, #1425, notifier #438).
- No push shows a host path: replies (Bot Chat and Pulse included), background tasks, failed turns, questions, approvals, calls, updates and phone changes show each MEDIA tag as 📎 and the file's name, or its type when the name is only a hash, in the plain and the sealed copy alike, and so do the answer card and the call screen that come with them; a reply's fenced code stays as written (2026-10-24, Eric's review, #1212, notifier #348).
- A reply's push stays quiet while its chat is on screen and in use (2026-10-22, #1132, notifier #301), and while a Predictive follow-up Hermes took in that chat runs, even with nobody touching the phone (2026-10-26, #1281); that includes replies to messages queued ahead of it while Conduit waits for its turn, through the fourth, which ends the wait, since the chat on screen shows them anyway (2026-10-26, Eric, #1290).
- A Pulse morning brief's push says only the brief's first line, cut to 200 characters; the lines under it are for its card (2026-10-25, notifier #357).
- Each Pulse push says how much it may interrupt, decided in code, never by the model. Time-sensitive: a pick held for a place at its moment, a reminder for a place as the user gets there or leaves, the same for a kind of shop walking past comes near (2026-10-28, notifier #435), and a follow-up that can't wait (its check said it's urgent, or it went at night or in a closed part of the day because later would be no use), at most three a day in the user's time zone, then active. Passive (Notification Center, with no sound or lit screen): anything else that goes while the phone says the user is busy (an event, or a Focus that holds calls; driving doesn't count), and a report whose pushed picks are all interests or far off. Active: the rest, the morning brief included. The reply carries `level` beside the envelope as routing, so the relay sees it with encryption on and `redact on` keeps it; the relay (0.20, `push-levels`) sets the alert's interruption level and relevance score (0.2, 0.5, 0.9), and an older relay sends it at the default level, as every other push goes. A build without the Time Sensitive Notifications entitlement gets a time-sensitive push as active (2026-10-27, Eric chose to build the gaps in order; notifier #424, #1379).
- A Pulse push about someone's birthday or anniversary, or whose words are about a gift, a surprise, health or money, says only "Pulse has something for you." while Hide private reminders on the Lock Screen is on (the default), whatever Show in notifications says: its words never leave the host in a push, the sealed payload says `private` for the extension to write that line in the App Language, and its card shows everything. A pairing with no key gets the line in English (2026-10-27, notifier #424, #1379).
- A push from a Bot Chat opens the Bot Chat (2026-10-16, #654), and a call from one opens the bot (2026-10-16, #630).
- A push from a Bot Chat names its bot as the Bots list does: its Bot Mode title, else its display name, else its profile id, never "default" for a named bot. Every push carries that name as `profile_name` (sealed with the content), which calls and the relay's plain copy use (2026-10-25, Eric's report, #1257, notifier #372).
- Notification status in Settings is for the active dashboard only (2026-10-05, #395).
- A notification from another workspace or profile, tapped during a call, doesn't switch to it: the switch would end the call, so the tap waits and opens once the call has ended and Conduit is on screen, however long the call lasts, and a notice over the screen says so, over a call's own screen too (with V2 off the drawer shell has no notice and keeps its error line, as before, which shows nothing during a call and drops it once the call ends or a newer tap replaces the waiting one). A newer tap replaces it. If Conduit closes meanwhile (which ends a call on the phone), the tap waits again at the next launch, unless it's over two hours old. A chat link, or a widget's or Shortcut's launch for another workspace, says to end the call first instead, in the same notice, since either can be tapped again and a tapped notification is gone. A call from Hermes opening its own chat (answered, or its notification tapped, a missed call's included) still switches, since talking to Hermes leaves the other call. Every call counts: on screen or minimised, Classic voice, CarPlay, the Watch and a call from Hermes (2026-10-26, #1297; found in #1286's review, where only chat links refused; waiting for the call, the notice and the relaunch came from #1297's reviews).
- Encryption keys rotate: every 7 days (30 before inline rotation), on Settings > Notifications > Rotate, or when the host asks (`hermes conduit-push e2e rotate`). The phone saves the new key before sending it, and both sides keep the replaced key 7 days for pushes and answers in flight. Rotation is per pairing and below every event kind, so reply, approval, question, failed turn, tasks and cron, phone changes, missed call, Pulse and Bot Chat pushes need no change. On the condition that nothing already working is disrupted: a pairing that never rotates (an older app or notifier) keeps sealing and opening pushes and answers with its one key, tested on both sides (2026-10-24, #1197 and notifier #344, Eric).
- The relay's plain copy is for pairings with no key. Rotation leaves it untouched: it neither reads nor changes the copy, and a pairing with no key never rotates (2026-10-24, #1197 and notifier #344, Eric).
- Keys rotate inline through a key exchange sealed with the current key (notifier 0.72+, `POST /e2e/rotate`): ML-KEM-768 with X25519 on iOS 26, X25519 alone below. A key handed over through the dashboard is replaced at once, and the next rotation after an update to iOS 26 is quantum-safe; the handover stays as the fallback when the chain breaks. Approved on the condition that iOS 17 to 25, older notifiers and the dashboard handover keep working as today (2026-10-24, #1213 and notifier #349, Eric).
- A quantum-safe pairing shows a shield (`lock.shield.fill`) instead of the padlock, in Settings > Notifications, on dashboard rows, and in the Watch's Settings for the iPhone's active dashboard. Approved on the condition that iOS 17 to 25, older notifiers and the dashboard handover keep working as today (2026-10-24, #1213 and notifier #349, Eric).
- The padlock is closed only when the host confirmed it seals with the key this iPhone holds, and that key isn't past 7 days plus the 7-day overlap. A host whose notifier can't rotate (before 0.71) keeps a closed padlock at any key age, with a caption asking for an update, since nothing on the phone could rotate it. A host that can't rotate is never shown as broken, so pairing with an older notifier is not disrupted (2026-10-24, #1197 and notifier #344, Eric).
- A cron job's push goes out though its worker process exits right after the turn: the host's exit waits for queued pushes, up to 3 seconds (after up to 10 for a call request still retrying, whose fallback is one of them) (2026-10-26, notifier #389, issue #388).
- A room invite is a push of its own (room.invite), which the relay sends only to a phone whose Conduit turned its `room_invite` preference on: off until then, and for preferences stored before it, since an app that doesn't know the type shows it as a reply ("Response ready", its generic copy for a type it doesn't know). A relay from before 0.21 refuses the type, so the plugin sends one only to a relay whose GET /v1/meta lists `room-invites`, read with the pairing's credential and held an hour. End-to-end encryption seals the room, its ids included, with the rest; with previews off the relay's copy ("Room invite", "Someone you've linked with invited you to a room.") leaves out the room's name and who it's from and keeps the Link's and room's ids to route the tap, as redaction does. It waits on the user, so it chimes with the attention sound (2026-10-27, #1381, notifier #425).
- Your agents' turns in a room someone else hosts send no reply or failure push and no automatic alert call: the room shows them, on its home's side, and the hidden chat each runs in (`Group: <room id>`) isn't one Conduit opens. Their approvals and questions still notify (2026-10-27, #1381, notifier #425; the gap #1351 recorded).

**Open gaps**
- Rotation narrows what a leaked key opens, but a key copied while in use still opens the pushes captured with it; there is no per-message ratchet.
- Still English: the relay's plain copy (pairings with no key), the redacted decision text, and a clarify body with no arguments (#1158).
- A private Pulse push is found by English words only: a gift, a surprise, health or money said in another language shows its words. Birthdays and anniversaries are found from what Pulse remembers, in any language (notifier #424).
- Conduit doesn't have the Time Sensitive Notifications entitlement yet, so a time-sensitive Pulse push arrives as active. It waits for the capability on the app's identifier and a regenerated Hermes Conduit App Store profile, since signing is manual (#1379).
- "Notify me when" choices are one set per iPhone, not per dashboard: the relay keeps one set per installation (#395).
- A registration update landing after a relay move is dropped rather than written onto the new registration (#865 follow-up, #1191); the move itself has no test seam (it registers through URLSession.shared).
- No app on main turns `room_invite` on, so room invites reach no phone yet: on the `linked-rooms` branch, C3c turns it on, with the invite push's copy in the App Language, its tap to the join card and Settings > Notifications' Room invites (see Linked Rooms).

**Checked:** 2026-11-03, LAA notification-detail migration; installed-device delivery remains pending.  2026-10-28, #1427 (a pick or reminder for a kind of shop walking past comes near pushes time-sensitive as a place's does, notifier #435); #1425 (the notification Hermes writes with `conduit_notify`, notifier #438, closing issue #1415's last gap; the relay, calls and encryption needed no change); #1416 (Show in notifications with Chat names and the profile subtitle, issue #1415, with notifier #436 for the relay's plain copy; the Watch mirrors it, and calls, encryption and decision cards needed no change); 2026-10-27, at #1383, carrying #1379 from the `pulse` branch (a Pulse push's level and private ones, with notifier #424: the extension's private line in the App Language; other pushes, the relay's plain copy, encryption and Settings > Notifications needed no change); #1381 with notifier #425 (room invite pushes, which the relay sends only to a Conduit that turns them on, and no reply or failure push for your agents' turns in rooms hosted elsewhere; the app's side waits for C3c on the `linked-rooms` branch); 2026-10-26, #1297 (a notification tapped during a call no longer switches and opens once the call ends, the gap #1292 recorded, kept across a relaunch, with a notice over the call's screen too, and so does one whose Bot Mode check fails during the call; the extension, the relay's copy, encryption and Settings needed no change); #1290 (the hold covers replies queued ahead of a follow-up); #1291 (queued pushes go out before a cron job's worker exits, notifier #389, issue #388); #1292 (Pulse pushes' Quiet for today button, from #1285 on the `pulse` branch, and a push tapped during a call, found in #1286's review; see Pulse); #1281 (a Predictive follow-up holds its chat's push); 2026-10-25, #1257 (a Bot Chat's push names its bot; `profile_name` for calls, the relay's plain copy and the Live Activity; notifier #372); the morning brief's push at notifier #357, carried in #1237; 2026-10-24, at #1213 (inline rotation, the shield and the Watch's row and footer; a pairing rotates at most once per run, a Rotate tap during a rotation joins it, and a verified key the Keychain refused stays pending and is shown as such; fork CI #85); #1212 (MEDIA tags in pushes, answer cards and the call screen); keys and padlock at #1197, carried in #1217 (fork CI #82); the registration update race at #1191; its relay registration error log redacted (bare hosts) at #1219.

## Pulse

Hermes speaking up on its own: the report a few times a day, the morning
brief, the daily look two weeks ahead and follow-ups, each landing as cards
on the Pulse screen, with what Pulse remembers from the chats (birthdays and
anniversaries every year among it) and the deadlines it finds in the
Shortcuts inbox, and what it learns from what the user does with its cards.
Before it writes it can look things up, and an event or reminder worth
adding comes as a suggestion the user adds with a tap. After something gets
done or an event ends it can bring up what comes next, and a card whose Do
it stalled comes back once. Once the user turns
it on, it knows where they are (see Where you are, for Pulse), and each push
says how much it may interrupt (see Notifications). It's a beta, so its app
side is only on the `pulse` branch.

**Siblings:** the Pulse screen (cards and their Why?, what Pulse looked at first among it, next steps and cards back after a Do it that stalled, with Why? saying when Do it was tapped, suggestion cards with Add, Not now and Undo, the morning brief's block and its fold, New and Earlier, thumbs
and the one-tap reason, Wrong time among them, Not now until later today, tomorrow or next week, Done and
Undo, Do it, Quiet for today and the quiet banner) · What Pulse learned (the
loudest each kind gets, what learning holds with Reset and Start over, the lessons
reasons and resets made, Undo) · What Pulse left out (the reports' and the look ahead's, and Bring it up) · Settings > Pulse (on and
off, model, nudge, budgets, home chat, the note to Pulse, quiet times and the night, deadlines from Shortcuts, Look things up first, Where you are and Walking past under it, Hide private reminders on the Lock Screen) · What
Pulse remembers (each kind, a yearly fact's day, where a deadline from the Shortcuts inbox came from, and the place a promise waits for) · Pulse
pushes (kinds pulse.noticed, pulse.brief and pulse.followup, titled per the
Notifications rulings, opening the Pulse screen, with Quiet for today, how much each may interrupt, and private ones) · the Watch (Pulse pushes there,
Quiet for today's button and a private push's line included; unchecked, see Open gaps) · a call from Hermes (Pulse may call only
once the user opts in) · the hidden Pulse chat · the notifier's loop (report, brief, the look ahead,
follow-ups, memory), its routes under /pulse and its capabilities · the Shortcuts inbox
(the report and the morning brief read it, and with Pulse memory on, new
events bring watches' checks forward and memory keeps the deadlines in them;
deleting events in Settings > Shortcuts inbox deletes those, and its page
says so) · the phone's calendar and reminders
(the report, the morning brief and the look ahead read them, the candidate list the events that ended since the last report, Pulse's turns look them up, a suggestion's Add and
Undo ask the phone for a change that the app that tapped applies without the phone's own card, and a push waits
while an event is on) · the people
picked in Settings > Calendar & phone > People (the look ahead brings up their birthdays, and People's caption says
so with a plugin that does) · the phone's status
and Focus (a push waits while it's driving or a Focus holds Hermes's calls, and Pulse's turns look up the status,
the contacts and the alarms) · Maps (Pulse's turns look up places they name, and from where the user is or a saved
place only with Where you are on) · where the user is (see Where you are, for Pulse) · web search (a follow-up about something said in a chat) · Phone change errors (the calendar and phone
tools' `pulse_turn` refusal, and what a suggestion's refusals say) · Phone data sync with the host (a change
approved on a card; past events within the window shared, read on the host for next steps) · Hermes's scheduled jobs and
its notes (the report reads them, with each job's health) · a new chat Do it starts, for an item from
no chat · the `hermes conduit-push pulse` commands

**Code**
- App, on the `pulse` branch only, so not in backticks (the map check reads main): Conduit/Views/V2/V2PulsePage.swift (the screen, the morning brief's block, What Pulse learned, What Pulse left out, suggestion cards with Add, Not now, Undo and its question), Conduit/Views/V2/V2ChatsView.swift (V2PulseButton in the Chats bar, Pulse's chat left out of the list and content search), Conduit/Views/V2/V2VoiceButton.swift (Pulse's chat left out of voice recents), Conduit/Views/PhoneSettingsViews.swift (People's caption on birthdays, with a plugin that reports `pulse_dates`), Conduit/Views/V2/V2Shell.swift (the `.pulse` route, full screen on a phone), Conduit/Services/PulseFeed.swift (cards, marks, ratings, which cards take Done and Do it and which ask why on a thumbs down, Do it's message per topic, a deadline's and a next step's among them, the brief's layout, which chat is Pulse's, what Pulse learned and left out, what a card's Why? says learning did, what Pulse looked at and when a card back after a stalled Do it had Do it tapped, and a suggestion's states and its Add, Not now and Undo calls), Conduit/Services/AppState+Pulse.swift and Conduit/Services/AppState.swift (opensPulseScreen, for pushes; pulseRememberedHomes, Pulse's chat per dashboard across launches; pulseFoldedBriefs, the briefs folded per dashboard across launches, the newest 30 of each and the one just folded; unfoldPulseCard, a card put back open in a folded brief; startPulseNewChat, the new chat Do it fills; quietPulseForToday, Quiet for today from a notification, which a call keeps from switching dashboards), Conduit/Services/PulseSettings.swift and Conduit/Views/PulseSettingsViews.swift (Settings > Pulse, quiet times, deadlines from Shortcuts, Look things up first, Where you are and Walking past, Hide private reminders on the Lock Screen, What Pulse remembers, a yearly fact's day, where a deadline came from and the place a promise waits for, and what a suggestion's refusals say), Conduit/Services/AppState+PhoneSync.swift (applyPulseApproval) and Conduit/Phone/PhoneSyncEngine.swift (approveFromCard: a change approved on a card, applied without the phone's own card), Conduit/Views/ShortcutInboxSettingsViews.swift (Settings > Shortcuts inbox's caption and delete-all message on Pulse's deadlines, with a plugin that reports `pulse_inbox`), Shared/Notifications/PulseNotifications.swift and ConduitNotificationService/NotificationService.swift (which Pulse pushes get Quiet for today), Shared/Notifications/NotificationCopy.swift (a private push's line, in the App Language), Shared/NotificationE2E.swift (pulseQuietGateways, the hosts whose pushes offer it, shared with the extension), Conduit/Services/NotificationCategories.swift and Conduit/ConduitApp.swift (its button, done in the background, and the retry), Conduit/Services/PushNotificationService.swift (pulseQuietTarget, the push's dashboard and gateway, checked again on the tap; pulseQuietAwaitsCall and takePendingPulseQuiet, the retry's wait for a call, kept across a relaunch on the day it was pressed)
- Loop: `notifier/pulse.py` (the tick, the report's candidate run, cards from turns, push copy, the model Pulse's calls outside its chat run on), `notifier/pulse_delivery.py`, `notifier/pulse_host.py`, `notifier/pulse_hermes.py`, `notifier/chat_takeover.py`
- Report: `notifier/pulse_report.py` (what it reads, the note to Pulse), `notifier/pulse_candidates.py` (the candidate list, which reads the note too, the router and the 30-day journal, which What Pulse left out lists)
- Memory, follow-ups and the brief: `notifier/pulse_memory.py`, `notifier/pulse_followup.py` (its checks read the note to Pulse), `notifier/pulse_brief.py` (what the brief reads: held cards, open items, the phone, the inbox, the note to Pulse, and what Pulse remembers related to today's events, from `today_related` in `notifier/pulse_places.py`)
- Quiet times: `notifier/pulse_quiet.py` (whether Pulse is quiet now, and until when); the tick's gates in `notifier/pulse.py`
- The right time: `notifier/pulse_hours.py` (the night, the parts of the day, when news is useful, and whether the user is busy); follow-ups' holds in `notifier/pulse_followup.py`, the report's caps in `notifier/pulse_candidates.py`, and the events on now in `notifier/phone_store.py`
- What happened since an item came up: `notifier/pulse_evidence.py` (later chats and cron runs, background processes); follow-up, held-reminder, brief-card, found-card and Do it checks read it with the item's chat in `notifier/pulse_followup.py`, its continuation through `notifier/pulse_hermes.py` (`chain_messages`), the phone's calendar and reminders and the report in `notifier/pulse_report.py`
- Yearly dates and the look ahead: `notifier/pulse_dates.py` (the dates that come back every year, from the picked people's birthdays in `notifier/phone_store.py` and memory's yearly facts, and their lead times), `notifier/pulse_ahead.py` (once a day before the brief: what it reads, its candidates, decided by `notifier/pulse_candidates.py`, and its cards, held for the brief); its run in `notifier/pulse.py`'s memory run, journaled by `notifier/pulse_store.py` (`add_run`, `journaled_refs`, `release_held`)
- Deadlines from the Shortcuts inbox: `notifier/pulse_memory.py` (`read_inbox`, its instructions and checks, after the chats in `notifier/pulse.py`'s memory run; `forget_inbox` in the tick, `forget_deleted` and `stop_inbox`), `notifier/inbox_store.py` (`received`, `present`), `notifier/pulse_store.py` (`keep_inbox`, which moves the inbox mark in the same write), their lead times in `notifier/pulse_dates.py` and their section and cards in `notifier/pulse_ahead.py`, their level in `notifier/pulse_learning.py`, and the inbox routes that delete theirs in `notifier/dashboard/plugin_api.py`
- What got done elsewhere: memory's close marks the thing's cards in `notifier/pulse_store.py` (`advance`, `found_cards`, `unmark_done`'s `put_back_at`, which keeps the checks off a card put back, and `end_rest`, which ends a done card's rest at its time without bringing it back), reminded commitments and word endings in `notifier/pulse_memory.py`, and the found-card checks and `read_first` in `notifier/pulse_followup.py`
- Learning: `notifier/pulse_prefs.py` (what thumbs, Do it and Done teach, how loudly things come up, and what a reset forgets); reasons, lessons and levels: `notifier/pulse_learning.py`; outcomes: `notifier/pulse_ledger.py`; store, with the signals: `notifier/pulse_store.py`
- Looking first and suggestions: `notifier/pulse_tools.py` (what a Pulse turn may call, and its caps), `notifier/pulse.py` (`pre_tool_call`, default deny), `notifier/pulse_proposals.py` (a suggestion kept, its card, Add, Not now and Undo, and what the card says), `notifier/phone_tool.py` (`proposed_add`, and the `pulse_turn` refusal), `notifier/phone_store.py` (`check_change`, `change_outcome`, and `add_change`'s `ask` and `change_id`), `notifier/pulse_store.py` (the proposals table, `swap_proposal`)
- How a push goes: `notifier/pulse_push.py` (its level, at most three time-sensitive a day, and whether it's private), `notifier/pulse.py` (`push_copy`), `notifier/events.py` and `notifier/e2e.py` (`level` beside the envelope, `private` sealed), `notifier/relay/src/server.mjs` (the alert's `interruption-level` and `relevance-score`)
- Where the user is: see Where you are, for Pulse
- Control: `notifier/pulse_control.py` (shared by the commands and the routes), `notifier/cli.py`, `notifier/dashboard/plugin_api.py` (/pulse)
- Tests: `notifier/tests/test_pulse.py` (with memory's closes), `notifier/tests/test_pulse_learning.py` (ratings, cards and the brief, and the checks that mark cards done), `notifier/tests/test_pulse_candidates.py`, `notifier/tests/test_pulse_prefs.py` (the learning), `notifier/tests/test_pulse_personas.py` (personas over two weeks, each against the same run without learning), `notifier/tests/test_pulse_hours.py` (the night, waiting while busy, when news is useful, Wrong time), `notifier/tests/test_pulse_dates.py` (the yearly dates, their lead times and the look ahead), `notifier/tests/test_pulse_inbox.py` (deadlines from the Shortcuts inbox: what's kept, when they come up, and how they're forgotten), `notifier/tests/test_pulse_tools.py` (what a Pulse turn may look up), `notifier/tests/test_pulse_proposals.py` (suggestions: kept, carded, added once, followed and undone), `notifier/tests/test_pulse_push.py` (a push's level and private pushes), `notifier/tests/test_pulse_places.py` (the brief's items related to today's events, with Where you are's tests); the app's ConduitTests/PulseFeedTests.swift (cards and their Why?, the brief's fold, What Pulse learned, What Pulse left out and what the look ahead left out, People's caption, Wrong time, Not now's choices at night, a card marked done while it's put off, a deadline's card and the Shortcuts inbox page's caption, what Pulse looked at, suggestion cards and their states, a next step's card, and a card back after a stalled Do it), ConduitTests/PulseSettingsTests.swift (Settings > Pulse, quiet times, the night, deadlines from Shortcuts, Look things up first, Where you are, Hide private reminders, a yearly fact's day, where a deadline came from and a promise's place in What Pulse remembers, and a suggestion's refusals), ConduitTests/PhoneSyncTests.swift (a change approved on a card), ConduitTests/NotificationCopyTests.swift (which Pulse pushes offer Quiet for today, and a private push's line) and ConduitTests/NotificationDashboardOwnershipTests.swift (which dashboard Quiet for today acts on), on `pulse`

**Rulings**
- The app side stays off main: public TestFlight builds main, and internal testers' builds come from `pulse` (2026-10-21, #1092). The notifier side is on its main, off by default (2026-10-21, notifier #275).
- No Pulse chat in sight: reports and the brief land as cards on the Pulse screen, and the home chat is hidden from Chats, search and voice recents (2026-10-22, #1116, notifier #291). The app remembers each dashboard's Pulse chat, so after a relaunch the Pulse button shows and the chat stays hidden at once; the remembered chat follows the feed, and goes when the feed names none, the plugin answers without Pulse or the dashboard is removed (2026-10-25, #1234, Eric's report: Pulse showed as a chat for a while after reopening).
- Pulse learns in code, not as a line in a prompt. Thumbs, Do it (opened, something sent, got done) and Done are signals it learns from slowly, older ones counting for less: which kinds, chats and timings are worth bringing up, and how loudly, a push acted on within the hour making its kind louder. The report's candidates and the follow-ups go by what it learned. Not now, and a card opened and left alone, teach nothing. A kind's level (push now, Pulse screen, brief, off) is the loudest it gets, as the user set it or "too often" did, and learning moves things only below it. A promise Hermes made that's overdue, and a commitment or asked reminder due within a day, come up whatever learning says, within that level. A thumbs-down asks one tap for why, on a report card too once the plugin reports `pulse_learns`, and the reason acts at once for the card's kind (a report card's topic), as What Pulse learned says. Two thumbs no longer step a kind along the ladder, and the steps they made before are retired once (2026-10-26, Eric asked for the five improvements; notifier #385, #1286; before, thumbs moved a kind along the ladder, 2026-10-22, notifier #284). Each report item is its own card with its own thumbs (2026-10-23, notifier #330).
- A report that finds nothing leaves no card (2026-10-23, notifier #324).
- The morning brief comes every day at its time (07:00 by default, an hour before the first report) and sums up what's still open: what's due or on the calendar today, open promises and things the user said they'd do, and what the phone's automations logged. Held news still comes as its own cards under it, and a brief that brought none shows as its summary block. Read, it folds from its header to one row saying when it came and what's left in it, and stays folded on that phone, across launches, until it's opened again; one whose cards are all handled folds by itself. A Pulse mark pointing into a folded brief opens it, and so does a card in it that comes back open, from Not now or with Undo; a Pulse push opens the screen at its top, where a new brief shows open until it's folded (2026-10-26, Eric asked for a way to fold the brief once it's been read; #1306). The next report leaves out what the brief already brought up, unless something about it changed. Settings > Pulse says the brief comes every day only to a plugin that reports `pulse_daily_brief` (2026-10-25, notifier #357, #1234, Eric's report: a 05:00 brief with nothing held never came).
- Not now hides a card without teaching Pulse anything, and the plain one (no time chosen) rests the item a week (2026-10-23, #1173, notifier #334); it stays neutral when Pulse learns from ratings (2026-10-24, Eric).
- Not now asks until when: later today (three hours, by 23:00 and by the night's start, or at night ten minutes before the next morning brief; not offered when that's under half an hour away on the phone's clock, or tomorrow), tomorrow or next week (those two ten minutes before the morning brief, in time for it). The card leaves the list and the thing it's about rests until then, and its cleared row, in a morning brief too, and the Undo bar say when it comes back. At that time it comes back as new, at the top, without a push, and one about something Pulse remembers, or a report item Pulse found on its own, has its chat read first, like a held card's before the brief: done meanwhile, it's marked done instead, and a card no run got to comes back unread rather than late. Nothing is learned either way. An app from before, or a plugin that doesn't report `pulse_rest`, keeps the plain Not now: the card stays away and the thing rests a week (2026-10-26, Eric asked for the five improvements; notifier #380, #1278. The night's start and the brief at night came with Pulse at the right time, 2026-10-26, when Eric chose to build the gaps in order; notifier #399, #1318).
- Report cards have Why? too. The candidate list gives each pick its reason (why now, and where it came from) apart from its line, the card carries it, and the app shows Why? on a report card when the plugin reports `pulse_card_why` and the reason isn't empty; a report written without the list has none. With a plugin from before, only follow-up cards show Why?, since every other card's why was a stock line. Before, the report line ended with the reason in brackets, every report item's card had the same stock why, which the app never showed, and a whole report's card showed a stock line, now cleared from earlier cards too (2026-10-26, Eric asked for the five improvements; notifier #381, #1283).
- What learning decided shows, and can be undone. A card's Why? names the biggest part learning played in bringing it up (a kind, a chat, an area of life or where Pulse found it, a timing, or how loudly a kind comes up), how strongly, and the votes behind it lately. What Pulse learned lists what learning holds, strongest first, each with Reset, and Start over forgets all of it; each is a lesson Undo takes back, and the levels and the lessons from reasons stay. The lean over Pulse's cards in general, which every vote makes, goes only with Start over. What Pulse left out lists what the latest reports considered and left out, and why: what learning or the user's own rules kept out first, then the report's own picking. Bring it up makes one a card on the Pulse screen without a push, and its thumbs, Do it and Done then teach Pulse about things like it. The app shows these to a plugin that reports `pulse_explains` (2026-10-26, Eric chose to build slice 3 of designs/pulse-learning.md; notifier #394, #1302).
- Pulse picks the time for a push. The night, in Settings > Pulse (22:00 to 07:00 by default, or none), holds a follow-up's push for the morning brief, or until the night ends when the brief comes over two hours later. A push also waits while an event on the phone's calendar is on (not all-day, free, cancelled or declined), while the phone said it was driving or on CarPlay in the last 15 minutes, or while a Focus that holds Hermes's calls is on; past three hours it comes up on the Pulse screen without one. Each check says when its news is useful (any time, office hours, the morning or the evening), and news is held until then and checked again first. What's urgent, or due before it would come (a day with no time counts as due by that day's night start), goes anyway. Wrong time on a thumbs down puts the card away until a better time and teaches nothing about the card; on a card that pushed it also keeps that kind from pushing in that part of the day (morning, midday, evening or night), a lesson Undo takes back. The report's picks are capped the same way, and at night go into the brief. Why? says what held a card. The app offers Wrong time and the Night row to a plugin that reports `pulse_hours` (2026-10-26, Eric: "The same reminder might be incredibly useful at 9 AM and infuriating at 11 PM", and he chose to build the gaps in order; notifier #399, #1318).
- Pulse gets louder on its own only within the channels and intensity the user allowed. It never turns on a channel they turned off and never grants calling: calls need an opt-in, and adding the kinds that may call asks first (2026-10-24, Eric).
- Tone stays out of what Pulse learns, and a reason given on a thumbs-down applies at once (2026-10-24, Eric).
- Pulse pushes follow the Notifications rulings: App Language from title_label, titled with the session title (2026-10-23, notifier #334).
- Code picks the report's items from a candidate list the model makes, and every candidate is journaled for 30 days (2026-10-24, notifier #337).
- Before Pulse speaks up about an item it reads what happened since, wherever: the item's chat and its continuation, other chats and cron runs on the same subject, what Hermes runs in the background, and the phone's calendar and reminders. That holds for follow-up checks, held reminders, cards waiting for the brief, the report, Do it checks and the checks of a report item Pulse found on its own. Pulse's own hidden chat stays out of the evidence (2026-10-24, Eric; notifier #346, #347). A long chat counts whole: checks read its newest lines and then its earlier ones on the same subject, and the report never takes an earlier turn in Pulse's own chat as news (2026-10-25, notifier #364, Eric's report: a card blamed a reminder job for bringing back finished items).
- Main reaches `pulse` by a merge commit, never a squash, so archives don't re-stitch old conflicts (2026-10-24, #1186; build 228's stitch lost the Chats Pulse button).
- Done and Do it work on every report item, one Pulse found on its own included. Do it opens the chat it was found in, or, for one from the calendar, reminders, Hermes's notes or scheduled jobs, or the Shortcuts inbox, a new chat in the dashboard's default profile, with the reminder in the composer, and only in the chat Do it's New Chat made. It starts that chat only when New Chat can start one at once: connecting, during a profile switch or with another new chat on its way, the Pulse screen says why instead. The Do it check then reads that chat with the others on the subject. Done on a found item marks only the card, and the next report reads it as done. On a found item the app shows them only to a plugin that reports `pulse_found_actions`; with an older plugin they stay on items about something Pulse remembers (2026-10-25, Eric; notifier #362, #1240; Eric asked why date and worth-knowing cards couldn't be acted on).
- What's finished stays finished. A reminder sent on with Do it, and Hermes's answer to it, can close a remembered item but never add one, and a commitment Pulse learns of more than half a day after its time (reading older chats) is kept as expired, never reminded (2026-10-25, Eric; notifier #364, Eric's report: a card blamed a reminder job for bringing back finished items).
- What got done elsewhere leaves the Pulse screen. When memory reads a chat that shows a remembered thing done or called off, the thing closes and its cards (follow-ups and report items, about it or about what it replaced) get Pulse's done mark in the same write, shown as "Done, seen in the chat": a held card leaves the brief, and one put off with Not now or Wrong time shows as done and doesn't come back. A commitment Pulse reminded the user of stays closable for two weeks, so an answer in any chat, or to the reminder, closes it; said again, it's a new item with its own reminder. A report item Pulse found on its own has its chats read again a day after it came and once more a day later, while it's on the screen and under three days old, at most three a run and last, on what the follow-up checks leave; held for the brief or put off with Not now, it's read before it goes in or comes back, like a remembered one, and one tapped Do it on is left to Do it's check; one found outside the chats is read without Pulse's own chat. Undo takes Pulse's mark off and reopens the thing while that close still holds it, and a card that was put off stays put off. A card put back after any of Pulse's marks isn't read again for a mark: it goes to the brief as it is, stays on the screen, or comes back from Not now unread, and only a new close or a new Do it marks it again. Pulse's marks teach nothing. On the Pulse screen, a card marked done while it's put off shows as done, with Undo, in a morning brief too, and one put off with Wrong time shows that reason under it, as a done card shows its reason (2026-10-26, Eric: "is there a way that pulse recognizes in later scans that a previously surfaced card is taken care of?"; notifier #400, #1326).
- After a plugin update the restarted dashboard takes Pulse over at once: a loop lease stamped with an older build is free, and one whose process has exited doesn't read as an older copy running, so Settings > Pulse and `pulse status` warn only while a process that loaded an older build really runs (2026-10-26, notifier #392, Eric's report: Pulse said the dashboard ran old code for a couple of minutes after the update had restarted it).
- Settings > Pulse's model runs all of Pulse: its turns (the reports and the morning brief), memory, the report's candidate list, and follow-up, held-reminder, brief-card, found-card and Do it checks. On "Same as the Pulse chat" the calls outside the chat use the Pulse chat's own model, as Hermes reads it back when it reopens the chat, unless Hermes's "Pulse memory" slot names one; a chat without a model of its own, or whose provider is gone, leaves them on Hermes's main model (2026-10-25, #1262, notifier #375, Eric's report: with the Pulse chat on Volcengine, report lists and a follow-up check ran on the main model and failed while it was out of capacity).
- Do it's message fits what the card is about. For something the user meant to do (a commitment, a reminder, a plan, a follow-up topic, a next step) it asks Hermes to take care of it; for what Hermes said it would do (a follow-up card, a promise), to go ahead; for a date, to help get ready; for a deadline, to help take care of it before then; for something watched, where it stands; for an interest, to tell more; for anything else, to look into it. The Do it button's icon has its colour set outright, so it shows on the button's accent fill (2026-10-25, #1275, Eric's report: the Do it line didn't always make sense for the card, and the button showed its title alone, pushed right).
- A note to Pulse, in the user's own words, from Settings > Pulse or `hermes conduit-push pulse note`: the report's candidate list, the report turn, the morning brief and the follow-up, held-card and found-card checks read it as the closing paragraph of their instructions, and where it says what to bring up or leave out it comes before Pulse's own rules. Up to 1,500 characters; memory and the Do it check don't read it. The app shows the field only to a plugin that reports `pulse_note` (2026-10-25, Eric asked for the five improvements; notifier #378, #1277).
- Quiet times: quiet days of the week and a vacation until a day in Settings > Pulse, and Quiet for today on the Pulse screen and as a Pulse notification's button. While quiet, Pulse sends nothing on its own: no report, look or morning brief, none it skipped goes late when the quiet ends at midnight, and a follow-up due to push waits for the first brief after. Memory, Do it's checks and a put-off card's return go on, and a report or look the user asks for still comes. Quiet for today lasts until midnight and never shortens a longer spell. The Pulse screen says Pulse is quiet and until when, with End quiet time for a spell. The notification's button works without opening Conduit, on the host the push came from (by its relay gateway) when that is the dashboard in use; otherwise, or when it can't reach Hermes, it says so, and that notification's tap tries again with Conduit open, switching dashboards as a tap on the push would. During a call it waits for the call to end, as a tapped notification does, and says so; of it and a tapped notification, whichever started waiting last is the one that goes through, and if Conduit closes meanwhile it waits again at the next launch, on the day it was pressed only, since it was Quiet for that day, and not once it's two hours old, as a tap. It opens the Pulse screen only on the push's own dashboard. A pairing with no key gets no Quiet for today button: the button acts on the push's host, so it needs a push Conduit could verify. Settings shows a vacation's day in the plugin's time zone, as the plugin keeps it, and the Pulse screen says when quiet ends on the phone's clock. The app shows all of it only to a plugin that reports `pulse_quiet` (2026-10-26, Eric asked for the five improvements; notifier #383, #1285; the wait for a call came in #1302, carrying #1297's wait for a tapped notification over to the retry, the call fix Eric asked for with them).
- Pulse remembers dates that come back every year and looks two weeks ahead. A birthday, an anniversary or another yearly date said in a chat is kept with its month and day, never expires, and stays open when a card about it is marked done; the people picked in Settings > Calendar & phone > People bring their birthdays, and a birthday said in a chat on the same day as a picked person's counts once. Birthdays and anniversaries come up two weeks ahead (or the first day Pulse knows of them, while over a day away), the day before and on the day; other yearly dates the day before and on the day; each lead time once a year. Once a day, from an hour before the morning brief and not while Pulse is quiet, one model call reads the next two weeks (the yearly dates, the phone's calendar and reminders, what Pulse remembers and what it brought up lately), words each date due and adds up to five things worth starting on today. Code decides as for the report, a date due a floor unless the call says it's done, covered or raised lately, and journals every candidate, so What Pulse left out lists the look ahead's too and says which left each out. What Pulse remembers and `pulse memory` show a yearly fact's day. What comes up is held for that morning's brief, or goes to the screen once the brief went; nothing from the look ahead pushes on its own except a pick held for a saved place or a kind of shop, which pushes when the user gets there (see Where you are, for Pulse), and a held card no brief took that day goes to the screen at midnight. With the follow-ups' budget spent or the call failing, the dates still come up in Pulse's own words. It runs with Pulse memory, on the follow-up budget whatever the follow-ups' switch, and `pulse ahead off` turns it off. People's caption says Pulse brings up their birthdays where the plugin reports `pulse_dates` (2026-10-27, Eric chose to build the gaps in order; notifier #407, #1339).
- Pulse memory keeps deadlines from the Shortcuts inbox, quietly. With memory on, each memory run reads what was logged since it last read, after the chats and on what they leave of memory's budget (a week back the first time; NFC tags, sounds and the last minute's uploads skipped), and keeps only a day by which something of the user's ends, renews, closes or is due: a free trial, a renewal, a bill, a return window, a booking, an expiring card or licence, never sales, deliveries or appointments. Code keeps one only when the words it came from and its day are in the event; one already over when read is kept as expired. A later event repeats, moves or closes it ("Payment received"), and so can a chat. Each comes up a week ahead and the day before, in its own section of the look ahead, as a floor; deadlines have their own level in What Pulse learned, starting held for the morning brief, so none pushes until the user turns them up, and a model's finds never make one. Done on its card closes it and Undo opens it again; Do it starts a new chat. A deadline is deleted a day after it's done, forgotten or expired, and at once when its event is deleted in Settings > Shortcuts inbox. Settings > Pulse's Deadlines from Shortcuts switch, under Memory, turns it off and forgets them, after asking. The app shows the switch, What Pulse remembers' Deadlines with who each is from and when it was logged, and the inbox page's caption to a plugin that reports `pulse_inbox` (2026-10-27, Eric's card "Keep deadlines from your phone's inbox in Pulse memory, like trial ends and bills?": Keep them quietly; notifier #410, #1341).
- Pulse looks first, then asks. With Look things up first on (the default; Settings > Pulse or `hermes conduit-push pulse look`), a Pulse turn may read the phone's calendar, reminders, alarms, contacts and status, look up places in Maps between places it names, never where the user is or their saved places (with Where you are on they may, and walking past's shop search on the phone is not a look-up; see Where you are, for Pulse), and on a follow-up about something said in a chat search the web: at most 6 look-ups a turn, 20 Maps and 10 web searches a day, and nothing else, whatever Hermes's approvals say. Why? on its cards says what it looked at. It never changes anything itself: an event or reminder it would add is checked as the calendar tool's write would check it and kept as a suggestion (at most 2 a turn and 5 a day), its own card once the turn's message is in, saying what it adds in words code writes from its fields, with times in the phone's time zone. Add asks the phone for that change once, never in the add-without-asking tier: the app that tapped Add applies it without the phone's own card within 15 minutes, and another device asks there. The card follows the change (adding, added, changed on the phone, couldn't add, not added, expired), and Undo, after asking, deletes what it added the same way, once. When the tapping app's exchange doesn't get the change to the phone, the Pulse screen says so, and its next exchange tries again. Not now drops it. A suggestion is always a card of its own, never one of a morning brief's. While a Pulse turn is in flight in its chat, the calendar and phone tools refuse changes from that chat, and from a call Hermes names no chat for (`pulse_turn`). The app shows the switch and Why?'s look-ups to a plugin that reports `pulse_look`, and suggestion cards to one that reports `pulse_proposals` (2026-10-27, Eric chose to build the gaps in order; notifier #415, #417, #1356).
- The morning brief brings what Pulse remembers about today's events: with Pulse memory on, for each timed event left today, soonest first, the open items that share a name with it (its people when the phone shares them, a name in its title) or a word few items have, at most five in all, looked up in code with no model, so the brief can say "lunch with Dan at 1: he started the new job on Monday" (2026-10-27, Eric chose to build the gaps in order; notifier #422).
- How much a Pulse push may interrupt, and a private one's words, follow the Notifications rulings; where the user is, the Where you are, for Pulse rulings (2026-10-27, notifier #420, #422, #423, #424, #1379).
- Pulse knows what comes next. The candidate list reads what got done since the last report and the timed events on the phone's calendar that ended since then, and may bring up a next step after one: the hotel once the flights are booked, the cleaning the dentist said to book. Code keeps one only when it names the done item or the ended event it follows, at most 2 a report. Next steps have a level of their own in What Pulse learned, held for the morning brief by default (Eric chose Morning brief, 2026-10-27), and their cards are titled "Next step", tinted indigo; Do it opens the chat of what it follows, or a new one. A job whose runs fail covers nothing (notifier 0.106.0, `pulse_next`).
- A Do it that stalled comes back once: nothing sent from the chat a day after Do it, or Pulse's checks finding it still not done, brings the card back at the next steps' level, never twice, and not once its item closed or the user marked it done, put it off or rated it not useful. Its Why? says when Do it was tapped in the App Language, from the feed's `back` and `back_acted_at` (notifier 0.107.0).
- A phone reminder comes up once, however often it's moved: the report's list keys each open reminder, and a card about one isn't made again within a week, or at all while it's open once its card was put away for good or rated not useful. A reminder due within a day still comes up the first time (2026-10-27, Eric: three cards for one cipher-lock reminder he kept moving back, "there just wasn't a reason to show it 3 times"; notifier #429, 0.106.1).

**Open gaps**
- Create Pulse chat in Settings > Pulse hasn't been tried on a real host: it must make a chat Pulse finds before anything is sent in it.
- The app paths above aren't checked by the map check while they live only on `pulse`; they go in backticks if the app side ever reaches main.
- What a Pulse push does on the Watch, which has no Pulse screen, hasn't been checked, Quiet for today's button included.
- The note to Pulse in Settings > Pulse hasn't been tried on a phone against notifier 0.78.2 (#1277).
- Not now's later today, tomorrow and next week haven't been tried on a phone against notifier 0.78.3 (#1278, #380).
- Why? on report cards hasn't been tried on a phone against notifier 0.80.1 (#1283, #381).
- Quiet for today from a Pulse notification hasn't been tried on a phone: its button runs in the background, where Conduit may still be connecting (#1285).
- Learning hasn't been tried on a phone against notifier 0.81.1, nor a report card's reasons (#1286, #385).
- What Pulse learned's Reset and Start over, Why?'s line on what learning did, and What Pulse left out haven't been tried on a phone against notifier 0.84.0 (#1302, #394).
- The night, waiting while busy, and Wrong time haven't been tried on a phone against notifier 0.86.0 (#1318, #399).
- What got done elsewhere hasn't been tried on a phone against notifier 0.87.0 (#1326, notifier #400).
- Yearly dates, the look ahead, What Pulse left out's look ahead section, a yearly fact's day in What Pulse remembers and People's caption haven't been tried on a phone against notifier 0.88.0 (#1339, notifier #407).
- Deadlines from the Shortcuts inbox haven't been tried on a phone against notifier 0.90.0, nor on real logged emails and notifications (#1341, notifier #410).
- Looking first and suggestion cards haven't been tried on a phone against notifier 0.98.0, nor a change approved on a card on one device and asked for on another (#1356, notifier #415, #417).
- The brief's items related to today's events, a push's level and private pushes haven't been tried on a phone against notifier 0.104.0 (#1379, notifier #422, #424).
- Next steps and cards back after a stalled Do it haven't been tried on a phone against notifier 0.107.0, nor on real ended events.
- Not now's choices read the night and the brief's time on the phone's clock, while the plugin keeps them in Pulse's time zone: the two differ only when Settings > Pulse sets a time zone other than the phone's.

**Checked:** 2026-10-28, at #1427, carrying #1426 from the `pulse` branch (the `pulse` branch's entry after #1426, adding the Walking past lines to main); at #1423 (the look ahead's ruling names its picks held for a place or a shop, and the look-ups' ruling points to Where you are, for Pulse, for Maps from where the user is and walking past's own search); 2026-10-27, at #1398, carrying the `pulse` branch's entry: #1392, with notifier 0.106.0, 0.106.1 and 0.107.0 (next steps: their title and tint, Do it's message and their row in What Pulse learned; a card back after a stalled Do it: its Why? in the App Language; the morning brief, pushes, the Watch and calls from Hermes needed no change); 2026-10-27, at #1383, carrying the `pulse` branch's entry: #1379 (Where you are, with notifier #420, #422 and #423, in its own entry; a push's level and private pushes, with notifier #424: Settings > Pulse's Where you are and Hide private reminders on the Lock Screen, the place a promise waits for on What Pulse remembers, "where you are" in what a card's turn looked at and the extension's private line; the brief's items related to today's events; the Pulse screen, Quiet for today, the Watch, calls from Hermes, the Shortcuts inbox and Do it's new chat needed no change); 2026-10-27, at #1375, carrying the `pulse` branch's entry: #1356 (looking first and suggestions, with notifier #415 and #417: Settings > Pulse's Look things up first, Why?'s line on what Pulse looked at, suggestion cards with Add, Not now and Undo and their states, and the phone applying a change approved on a card, saying so when its exchange didn't get it or it doesn't share its calendar; the morning brief's block leaves suggestions out, each its own card; Phone change errors and Phone data sync with the host gained their Pulse rulings); 2026-10-27, at #1345, carrying the `pulse` branch's entry: #1341 (deadlines from the Shortcuts inbox, with notifier #410: Settings > Pulse's Deadlines from Shortcuts switch, What Pulse remembers' Deadlines with who each is from and when it was logged, deadline cards with Done and Do it's message, What Pulse learned's Deadlines row and the inbox as a place, and Settings > Shortcuts inbox's caption and delete-all message); 2026-10-27, at #1340, carrying the `pulse` branch's entry: #1339 (yearly dates and the look ahead, with notifier #407: birthdays and anniversaries from the chats and the picked people every year, the daily look two weeks ahead held for the brief, What Pulse left out's look ahead section, a yearly fact's day in What Pulse remembers, and People's caption, which says Pulse's memory has to be on); at #1332, carrying the `pulse` branch's entry: #1318 (Pulse at the right time, with notifier #399: the night, waiting while busy, Wrong time and its lesson, and Not now's choices at night) and #1326 (what got done elsewhere, with notifier #400: memory's close marks the thing's cards, a reminded commitment stays closable for two weeks, report items Pulse found on its own are read again, a card put back with Undo isn't marked again from its chat, and a card done while it's put off shows as done, with Undo and Wrong time under it when that put it off); at #1308, carrying the `pulse` branch's entry: #1302 (what learning decided, with notifier #394: Why? names it, What Pulse learned's Reset and Start over, and What Pulse left out with Bring it up; and Quiet for today's retry waits for a call, kept across a relaunch on the day it was pressed) and #1306 (the morning brief folds from its header and stays folded until it's opened again or a card in it comes back open); at #1297 (a Pulse push tapped during a call no longer switches and opens once the call ends, like any notification, and Quiet for today's retry waits for the call the same way; the `pulse` branch gets both with its port); at #1293 with notifier #392 (the lease after a plugin update; the `pulse` branch's older-copy line needed no change); at #1292 (the Watch joins Siblings), carrying the `pulse` branch's entry: #1286 (learning, with notifier #385), #1285 (quiet times, with notifier #383), #1283 (Why? on report cards, with notifier #381), #1278 (Not now until when, with notifier #380), #1277 (the note to Pulse, with notifier #378) and #1275 (Do it's message and icon); 2026-10-25, at #1266, with #1264 on the `pulse` branch and notifier #375 (Pulse's model, ruled in #1262); the app side at #1240 on the `pulse` branch, with notifier #362 and #364, carried to main in #1241.

## Where you are, for Pulse

Pulse using where the user is, once they turn it on: what they said they'd
do at a saved place comes up as they get there or leave, a pick from the
daily look ahead can wait for a place or a kind of shop the phone watches
(walking past), and Pulse's look-ups can start from where they are. Like the
rest of Pulse's, its app side is only on the `pulse` branch.

**Siblings:** Settings > Pulse's Where you are and Walking past switches and their captions · What Pulse
remembers (the place a promise waits for, and the saved place it names) ·
location sharing (Settings > Location: sharing in the background, its pause,
saved and private places, When Hermes read your location) · the notifier's
location store and its arrivals and departures, in each profile that reads
the location · the place rules (call limits and jobs by place read the same
arrivals) · Pulse's follow-ups, the daily look ahead and the Pulse screen (a
held pick's card and its Why?) · Pulse's look-ups (`conduit_location`, and
Maps from "me" or a saved place) · Pulse pushes (a reminder for a place, or a
pick at its moment, goes time-sensitive; see Notifications) · the Watch
(those pushes there) · walking past (the shops the phone watches with a
second CLMonitor, Apple Maps search on the phone, the sealed reply to a
location batch, `spot_entries` in the next one) · the `hermes conduit-push
pulse where`, `pulse spots` and `pulse status` commands (`pulse status` shows Where you are; walking past's state and entries are in `pulse spots`) · the privacy policy
(notifier docs/privacy: what Pulse keeps of walking past and how to turn it off)

**Code**
- App, on the `pulse` branch only, so not in backticks (the map check reads main): Conduit/Services/PulseSettings.swift (PulseState's whereYouAre, whereReady and walkingPast, PulseMemoryPlace), Conduit/Views/PulseSettingsViews.swift (the switch, its caption and the line when Pulse can't read the location yet, the Walking past switch, its caption and the lines when this iPhone isn't watching shops (Location settings, or saved places using every place iOS lets Conduit watch), which update as Location settings change, either switch or Pulse's own off, turned off here or found off when the page loads, stopping this iPhone's watches at once through LocationSharingController.forgetSpots, and all three on sending at once so the reply brings the shops to watch; a reply to a batch sent before the off is ignored and a batch still connecting then carries no shop entries, shops becoming allowed again in iOS Settings sends at once, and a change made elsewhere otherwise reaches this iPhone with the host's next reply, and a promise's place in What Pulse remembers), Conduit/Services/PulseFeed.swift (pulseReadsWhere, and "where you are" in what a card's turn looked at), Conduit/Location/PulseSpotWatcher.swift (walking past: the shops searched and watched, first state, entries), Shared/Location/LocationSpots.swift (watches, entries, the sealed reply, PulseSpotState), Conduit/Location/LocationSharingController.swift (watchesSpots, spotEntered, sendNow's spot_entries and spots_room), Conduit/Location/LocationSyncEngine.swift (spotsReplied), Shared/Location/LocationBatch.swift and Shared/Location/LocationSharedStore.swift (spot entries in the batch and unsent, spots.json)
- Location settings the Walking past lines follow: `Conduit/Views/LocationSettingsViews.swift` (background sharing at Precise, Always and Precise Location for Conduit, and saved places, whose count can leave iOS no room to watch shops)
- Notifier: `notifier/pulse_places.py` (the switch and whether the phone shares in the background, moments, place words to saved places, what waits for a place, what Pulse remembers about a place, the look ahead's picks held for a place with `bring_up`, `settle_picks` and `release_picks`, and what `pulse where` says), `notifier/pulse_followup.py` (`waits_for_place`, `place_reached`), `notifier/pulse_ahead.py` (a pick's `moment`), `notifier/pulse_memory.py` (the place words), `notifier/pulse_store.py` (moments, `place_words` and `place_on`, and the cards at level `moment`), `notifier/pulse_tools.py` (location reads behind the switch), `notifier/dashboard/plugin_api.py` (`_location_ingest` hands arrivals and departures to Pulse), `notifier/pulse_control.py` (`where`, `where_ready`, a memory item's `place`), `notifier/cli.py` (`pulse where`, `pulse spots`), `notifier/pulse_spots.py` (walking past: watches by intent and circle, the reply, entries made moments with their reach, lateness), `notifier/location_store.py` (`spot_entries`, `spots_aad` and the sealed `reply`, only at Precise), `notifier/docs/privacy/index.html` (what Pulse keeps of walking past)
- Tests: `notifier/tests/test_pulse_places.py` (the switch, moments, places in what memory keeps, a reminder that waits for its place, and what a place brings up), `notifier/tests/test_pulse_held.py` (the look ahead's picks held for a place), `notifier/tests/test_pulse_spots.py` (walking past); the app's ConduitTests/PulseSettingsTests.swift (Where you are, Walking past's state, and a promise's place in What Pulse remembers), ConduitTests/LocationSharingTests.swift (Walking past turned off drops the shop entries waiting to be sent) and ConduitTests/LocationSpotsTests.swift (walking past: the shared vector, the batch, the watcher), on `pulse`

**Rulings**
- Where you are is off until the user turns it on, in Settings > Pulse or with `hermes conduit-push pulse where on`, and separate from sharing location with Hermes. Pulse reads where the user is only while it's on and Conduit shares the location in the background, not paused; Settings > Pulse says when it can't read it yet. A private place is never read. Off reads nothing and deletes the arrivals and departures and the shops come near that Pulse kept, and so do turning Pulse off and wiping location (turning walking past off deletes the shops alone); the places on what Pulse remembers stay, like the rest of its memory. The app shows the switch, a promise's place and "where you are" in Why?'s look-ups to a plugin that reports `pulse_where` (2026-10-27, Eric's card on step 5: Opt in; notifier #420, #1379; the shops, 2026-10-28, Eric in the Pulse thread, as for walking past below).
- A commitment or promise said for a place ("next time I'm at Costco", "when I leave work") keeps the place's words, only when they're on the item's own line, never guessed. They name a saved place by its name or its kind ("home", "work" or "the office", "the gym", "school"), and a kind's words name only a place of that kind; words that name no saved place match one saved later. The item waits for its place, 30 days or a week past its date, instead of checks on a schedule. Getting there (or leaving, when that's what was said) makes it due: checked as any follow-up, with where the user is and what Pulse remembers about the place, its reminder goes at once and time-sensitive, and Why? says so. Nothing is made due at night, on a quiet day, in a part of the day closed for follow-ups, during an event or a Focus that holds calls (driving doesn't count), or with follow-ups off or kept for the brief: it waits for the next time (2026-10-27, notifier #420, #422).
- Arrivals and departures at saved, non-private places, at most 15 minutes old, reach Pulse from `/location/ingest`, here and in each profile that reads this location, and Pulse handles them first on its next tick; each is kept a day. One with nothing waiting for it says nothing yet: what it would have brought up is kept for `pulse where` to list, to judge before it speaks (2026-10-27, notifier #420, #422).
- The daily look ahead may hold a pick that would push for a saved place it listed, until the start of the pick's day and at most two weeks, ten at once. The held card waits off the Pulse screen, read every six hours like a card held for the brief. The first time the user gets to (or leaves) the place where Pulse may speak up, a turn of its own brings it up, one pick a moment, looking things up first but never the web, and pushes as "Pulse noticed something", time-sensitive. A turn that doesn't go out leaves it waiting. At its window's end, with Where you are off, or once its kind is made quieter than a push, it comes on the screen without a notification; done while it waited, it goes where it was made, as seen (2026-10-27, notifier #423, #424).
- Walking past: the look ahead may hold a pick for a kind of shop (`"moment": {"spot": "a florist"}`), held as a saved place's pick is, in the same window and the same ten at once, and an item said for a place that matches no saved place is watched by its words. Only search words go to the phone, in the sealed reply to a location batch that carries `spot_entries`, at most six; it searches Apple Maps near where it is, watches the nearest three per search word, taken in turn, with a second CLMonitor in what saved places leave of iOS's twenty (at most ten in all), searches again after moving 1 km (at most every 30 minutes) or starting or stopping driving, and reports the shop's name, when, and a fresh fix's distance, accuracy and speed, never the shop's coordinates. Only with Pulse, Where you are and walking past on (on by default; the Walking past switch in Settings > Pulse, shown under Where you are while it's on and only when GET /pulse reports `spots` (notifier 0.111.0, so an older plugin shows no switch), `pulse spots off` or PUT /pulse's `spots` turns it off alone and forgets its entries; its caption says what the phone searches and what the gateway learns), and while background sharing is at Precise, with Always and precise location, not paused; nothing inside a private place. The phone's Apple Maps search is its own, not one of Pulse's look-ups: it doesn't count against their caps, and the host learns only what the phone reports of an entry. Each watch has an intent sizing its circle, aimed at a useful chance to act rather than the shop's edge: an opportunity (a pick's default) 750 m walking and 3 km driving, any entry counts; an errand (an item's default) 100 m, the fix inside it; an arrival 100 m, the fix inside with its accuracy; the look ahead may set its own `radius_m`, within its intent's bounds (an opportunity's 500 m to 5 km, an errand's and an arrival's 50 to 300 m). The phone's search has no daily cap: it runs on the phone, costs the host nothing, and only moving 1 km or starting or stopping driving sets it off, at most every 30 minutes. Pulse says the user came near the shop or got to it or right by it, never that they went in. Every entry is kept 30 days with how late iOS told the app (`pulse spots`), and it ships live, no shadow mode (2026-10-28, Eric in the Pulse thread; notifier #435, #1414).
- With Where you are on, Pulse's look-ups may read `conduit_location` and ask Maps from "me" or a saved place, within the look-ups' caps, each read listed in Settings > Location's When Hermes read your location under the Pulse chat (2026-10-27, notifier #420).

**Open gaps**
- None of it has been tried on a phone against notifier 0.104.0, nor the Walking past switch and its caption against notifier 0.111.0, nor arrivals from a real day's location sharing (#1379, #1426, notifier #420, #422, #423, #424).
- A held pick also matches another saved place with the same name: the model names the place by its name, and the name keeps a pick working after its place is saved again (notifier #424).
- Walking past hasn't been tried on a phone: how late iOS fires for 100 m circles, and whether a 3 km driving circle helps or nags, are what the kept timings are for (notifier #435, #1414). Arriving at or leaving a place that is neither saved nor a watched shop still wakes nothing.
- An item said for a place that has no saved place keeps waiting for one until it expires; meanwhile, with walking past on, its words are watched as a kind of shop and coming near one makes it due as getting there would. What Pulse remembers says it waits, but nothing asks the user to save the place.

**Checked:** 2026-10-28, at #1427, carrying #1426 from the `pulse` branch (the Walking past switch and its caption in Settings > Pulse, closing that gap, with the plugin version that shows it and the Location settings its lines follow; the shops' deletion cites the walking-past decision); at #1423, carrying the `pulse` branch's entry: #1414 (walking past, from notifier #435 and the app's spot watcher; the rest as at #1379).

## Artifacts

The files, pages and links Hermes made, listed for every chat (the Chats
bar's Artifacts page) or for one chat (its … menu), opened in the chat's own
viewers, with Show in Chat. Beside the list, the Folder tab (Workspace files).

**Siblings:** the Artifacts page · a chat's own Artifacts sheet · the panel
beside the chat on a wide window · Bot Chats
(kept in the bot's own profile) · All (every included profile's chats) ·
group rooms (no Artifacts list) · the notifier's artifacts route · README.md

**Code**
- List model and merge: `Conduit/Services/Artifacts.swift` (ArtifactItem, ArtifactSource, ArtifactFeed, ArtifactsClient)
- Which stores a list reads, a chat's ids, Show in Chat: `Conduit/Services/AppState+Artifacts.swift` (artifactSources, activeChatArtifactSessionIDs, botChatIDs, showArtifactInChat)
- Screens: `Conduit/Views/V2/V2ArtifactsViews.swift`
- A chat's store: `Conduit/Services/AppState.swift` (botStoreProfile, openLinkedBotChat, openOtherProfileChat)
- Host: `notifier/artifacts_index.py`, `notifier/dashboard/plugin_api.py` (GET /artifacts, one profile per request)

**Rulings**
- A list reads each store the chats it covers are kept in: a Bot Chat's sheet reads the bot's profile, and the Artifacts page reads the profile in use, each other profile All shows while it's on, and every other bot's Bot Chat, merged newest first (2026-10-24, #1203, Eric's report).
- In the LAA build an unsupported Artifacts list states that it is unavailable on this Hermes server; plugin updates are handled by HQ.
- Stores are read one at a time (the host reads two lists at once at most) and each shows as it arrives; a refresh keeps the list it is refreshing until every store answers. A bot's chat or other profile that can't be read leaves the rest listed.
- A bot whose profile is read whole (the profile in use, or one All shows) isn't read again for its Bot Chat; that chat's rows still go by the bot's name and open the way Bots opens them.
- The profile in use is always read, even when All leaves it out.
- A Bot Chat has no row in the workspace's chat list, so its ⋯ menu finds its ids from the chat itself (with the durable id Hermes confirmed under the bot's profile, so a relaunch or a reopened runtime still finds it) and the roster's registry id and lineage tip (2026-10-24, #1218, Eric's report: the item was greyed out).
- A picture image generation made is listed: the host reads `image_generate`'s result, a saved file as a written image and a hosted one as an image link (2026-10-24, #1218 with notifier #353, plugin 0.71.1, Eric's report: a bot's generated pictures were missing).
- A Bot Chat is listed though Hermes keeps it hidden: the host reads a chat asked for by id whether hidden or not, and a profile's whole list takes its hidden "Bot Chat" session and the sessions continuing it, while other hidden chats (a group room member's turns) stay out (2026-10-25, #1272 with notifier #376, plugin 0.78.1, Eric's report: a bot's pictures were still missing from both lists).
- On a window with room for the chat and the panel, ⋯ › Artifacts opens beside the chat instead of in a sheet, with its own search field; a phone keeps the sheet (2026-10-27, #1399).
- One host path is one artifact across stores: profiles share the host's files, so a file two stores list shows once, at its newest mention.
- A file still opening is dropped when the list moves to another server or profile, and only the latest open clears the spinner. Every reload, including one on a dashboard without artifacts, outdates the request before it (2026-10-24, from #895's review, #1191).

**Open gaps**
- Group rooms' messages aren't listed: a room has no Artifacts list, and its members' replies stay out of the Artifacts page.

**Checked:** 2026-10-27, #1399 (the panel and the Folder tab); #1272 with notifier #376; the sheet's ids at #1218; the page and Show in Chat at #1203; opens and reloads at #1191.

## Workspace files

The Folder beside Artifacts: the open chat's working folder or a project's,
browsed as a tree, searched, previewed, edited and changed, and a file path a
reply names opened there (#1389).

**Siblings:** a chat's ⋯ › Artifacts sheet (Folder tab) · the panel beside
the chat on a wide window · the Chats bar's Artifacts page (projects' folders
only) · + › Workspace in the drawer shell (V2 off, which has no Artifacts) ·
file paths in replies (Links in messages) · group rooms (a tapped path opens
the Folder on its own) · Bot Chats (the bot's profile) · the notifier's
workspace routes · the project folder picker (same Hermes listing) · Files
prepared for preview (how the Folder opens pages and Quick Look) ·
README.md

**Code**
- Client and path links: `Conduit/Services/WorkspaceFiles.swift` (WorkspaceFilesClient, WorkspacePathLinks, WorkspaceRoot, WorkspaceReveal)
- Roots, profile, reveal and refresh: `Conduit/Services/AppState+Workspace.swift` (workspaceRoots, workspaceProfile, absoluteWorkspacePath, revealWorkspaceFile, noteWorkspaceToolCompleted, readWorkspaceText, workspaceDirectoryEntries)
- Tree, search, viewing and changes: `Conduit/Services/WorkspaceExplorer.swift`
- Screens: `Conduit/Views/V2/V2WorkspaceViews.swift` (WorkspaceFolderView, WorkspaceFileSheet, WorkspaceMoveSheet), `Conduit/Views/V2/V2ArtifactsViews.swift` (ChatArtifactsContent, the page's tabs), `Conduit/Views/V2/V2ConversationScreen.swift` (ChatSidePanel, openArtifacts), `Conduit/Views/ChatSupportSheets.swift` (WorkspaceSheet), `Conduit/Views/RootView.swift`, `Conduit/Views/Components/ComposerBar.swift` (+ › Workspace)
- Links: `Conduit/Views/Components/SelectableTextView.swift` (bridge), `Conduit/Services/ConduitAppLink.swift` (file)
- State: `Conduit/Models/Models.swift` (WorkspaceEntry, WorkspaceFilePreview), `Conduit/Services/AppState.swift` (workspaceReveal, workspaceChanges, showWorkspaceSheet, openWorkspace)
- Tests: `ConduitTests/WorkspaceFilesTests.swift`, `ConduitTests/AppStateMultiDashboardTests.swift` (workspace listing and file pick)
- Host: `notifier/workspace_files.py` (notifier #431), `notifier/dashboard/plugin_api.py` (/workspace/list, search, recent and the POST actions; capability workspace-files)

**Rulings**
- The Folder lives in Artifacts, not behind the composer's +: a tab in the chat's ⋯ › Artifacts sheet, beside the chat on a wide window, and on the Chats bar's Artifacts page. + › Workspace stays only in the drawer shell, which has no Artifacts (2026-10-27, #1399, Eric: "+" hurt visibility).
- The full explorer: previews, search, Recently Changed, new folder and file, rename, move, duplicate, delete with a confirmation, upload, and text editing that refuses a save over a file changed since it was opened (Replace It or Keep Editing) (2026-10-27, #1399, Eric picked it).
- The tree starts at the chat's folder and switches to a project's folder, never above them; the plugin keeps every path inside the root it's given and leaves out files holding keys or passwords. Hermes' own file routes already reach the home folder, so this scopes the view rather than guarding the host: on a personal install the plugin takes any folder as a root, and on a hosted or locked install only one inside Hermes' files folder (2026-10-27, #1399).
- Without the plugin's workspace routes the Folder still browses and opens files through Hermes' own listing; search, Recently Changed and changes are unavailable. The upstream build asks for a plugin update; LAA explains that these actions are unavailable on this Hermes server.
- A path in a reply is a link when inline code names one, or when plain text names a path with a folder and a known file type; a relative path is in the chat's folder. It opens in the Folder, at the file, switching to the chat's or a project's folder that holds it. A file in none of them opens to read only, outside the tree, as Hermes' own file routes would show it (2026-10-27, #1399).
- A tool that writes, moves or deletes files, or runs commands, refreshes an open Folder when it completes; nothing polls.
- An answer for another dashboard, profile or folder is dropped, its failure too, and only the latest file picked shows.

**Open gaps**
- Group rooms have no Artifacts: a path tapped in a room opens the Folder on its own, at the projects' folders.

**Checked:** 2026-10-28, #1407 with notifier #431 and its follow-up; 2026-10-27, #1399 with notifier #431.

## Bots: create and edit

New Bot and Edit Bot, and what they write to the bot's Hermes profile.
Hermes Desktop's bot editor writes the same records, so both apps show the
same bot.

**Siblings:** New Bot · Edit Bot · Hermes Desktop's bot editor (same
profile records) · the bot's face in the Bots list, its Bot Chat and group
rooms · generated pictures, shared with group pictures · profile pictures in the profile picker · the SOUL a new bot is
born with (the messaging section older gateways need) · the Bots list's row
menu (New Chat, Groups, Pin, Hide, Duplicate, Delete) and its Hidden section,
as on Desktop's bot row · Edit Bot's MCP catalog (adding a server with
its keys, OAuth sign-in through Safari, and the sign-in loopback shared with
Hermes sign-in) · the text that describes them (the editor's footers
and README.md's bots line)

**Code**
- Editor: `Conduit/Views/BotEditorSheet.swift`, `Conduit/Views/BotModelPicker.swift`, `Conduit/Views/BotCapabilitiesView.swift`, `Conduit/Views/BotRosterView.swift`
- Writes: `Conduit/Services/BotManagement.swift` (BotCreateRequest, BotCapabilities, BotSoul, BotMetaPatch), `Conduit/Services/AppState.swift` (createBot, updateBot, saveBotModel, loadBotCapabilities, openNewBotChat), `Conduit/Services/HermesClient.swift` (createBotProfile, describeBotProfile, configureBotProfile, configureBotModel, botRuntimeCheck)
- Roster: `Conduit/Services/BotModeModels.swift`
- MCP catalog and sign-in: `Conduit/Views/BotCapabilitiesView.swift` (catalogRow, signInRow, BotMcpKeysSheet, BotMcpBrowserView), `Conduit/Services/BotMcpSetup.swift`, `Conduit/Services/AppState.swift` (loadBotMcpSetup, addBotMcpServer, signInBotMcpServer), `Conduit/Services/HermesClient.swift` (botMcpCatalog, botMcpServers, addBotMcpServer, setBotMcpKey, testBotMcpServer, botMcpOAuth), `Conduit/Services/NativeOAuth.swift` (NativeOAuthLoopbackServer's relay mode, NativeOAuthFlow.callbackValues)
- Row menu: `Conduit/Views/BotRosterView.swift` (BotRosterRow, botRooms, the Hidden section), `Conduit/Services/BotManagement.swift` (BotDuplicate), `Conduit/Services/AppState.swift` (duplicateBot, setBotHidden, setBotPinned), `Conduit/Views/GroupChatView.swift` (GroupCreateSheet's preselected bots)
- Generated pictures: `Conduit/Views/GeneratePictureSheet.swift`, `Conduit/Services/PictureGeneration.swift`, `Conduit/Services/GroupRoomPictures.swift` (group pictures' list and upload), `Conduit/Views/GroupChatView.swift` (GroupRoomPicturePicker, GroupRoomActionItems), `Conduit/Views/V2/V2ConversationScreen.swift` (the V2 room menu's picker), `Conduit/Services/AppState.swift` (refreshPictureGeneration, generatePicture), `Conduit/Services/HermesClient.swift` (imageGenerationAvailable, generateImage)

**Rulings**
- A bot's look lives on Hermes: title, color and picture kind in `ui_meta['hermes-bots']`, the picture in the profile's asset store, never on the device (2026-10-02, #297; 2026-10-14, #580).
- New Bot does what Desktop's does: it copies the main profile's settings and shares its keys and accounts unless Advanced says otherwise (Start From another bot or a fresh profile, a separate copy of the keys, no bundled skills), then introduces itself only when its profile can reach a model (2026-10-23, Eric asked for Desktop parity).
- An edited bot always keeps a model of its own: Edit Bot offers no "Same as Main Profile", since `profiles.configure` pins a provider and model and has no way to clear the pin (2026-10-23).
- On Edit Bot, a model pick the gateway guards (expensive or data-training) is saved only after the user confirms its message (2026-10-23).
- Skills, tools and MCP write only the sections the user changed; a new bot's lists start from its Start From profile, as on Desktop. A fresh profile offers no lists until it exists, since its set is Hermes' defaults (Desktop shows the main profile's instead) (2026-10-24, #1177).
- A bot keeps at least one tool on: `enabled_toolsets: []` means Hermes' default tools, so turning every tool off can't be saved (2026-10-24, #1177).
- MCP servers are plain on/off per server: `enabled_mcp_servers: []` turns them all off (2026-10-24, #1177).
- Edit Bot adds servers from Hermes' catalog (`mcp.catalog`) the way Desktop's Set Up does: `mcp.servers.add` from the preset, each typed key through `mcp.servers.set_api_key` (blank ones skipped), then `mcp.servers.test`. Hermes writes the server at once, so it stays even if the editor is cancelled, as on Desktop. Keys go to Hermes and aren't kept on the phone (2026-10-24).
- An OAuth server (from `mcp.servers.list`, or the add reply) signs in in Safari. Hermes runs the flow and keeps the tokens; the redirect comes back to a loopback on the phone, which hands it to Hermes (`client_redirect_uri` and `mcp.servers.oauth.callback`, as Desktop does for a remote Hermes). A Hermes that ignores the redirect is told to update rather than opening a page that can't finish (2026-10-24).
- New Bot offers no catalog: the server and its keys live in the bot's profile, which doesn't exist until Create. Desktop creates the profile early instead; Conduit says to add them in Edit Bot (2026-10-24).
- Generated pictures come from Hermes' own image generation (`image.generate`). Generate shows only when Hermes says a backend is set up, and the bot editor and group pictures share one sheet (2026-10-24, #1179).
- A group picture read or change that a dashboard or room switch overtook commits nothing and says nothing, on success and failure alike (#862 follow-up, #1191).
- Duplicate makes `<name>-2` (the first free number) as a full `clone_from` copy, then copies the look with " (copy)" on the title, as Desktop's `duplicateBot` does. A clone doesn't copy the asset store, so Conduit copies the photo itself and only claims one that landed; the copy is neither hidden nor pinned, whatever the original is (2026-10-24, #1192).
- Hide is the ui_meta `hidden` flag Desktop writes: a hidden bot moves to a collapsed Hidden section at the end of the list, and Desktop hides it too. It keeps working and keeps its rooms, but isn't offered for a new group, whose picker lists visible bots only (2026-10-24, #1192).
- Groups lists the hosted rooms the bot is in, then New Group Chat with the bot already picked. Hosted groups can't add or remove members after they start, so there's no Add to Group (2026-10-24).

**Open gaps**
- New Bot's model pick isn't guarded: `profiles.create` pins it without the gateway's expensive-model check, the same as on Desktop.
- Desktop's drawn faces, shapes and pets show only as stills; Conduit draws an initial on the color.
- The group picture switch guard has no test: it needs a ready DashboardTicketBridge double and a room switch mid-request (#1191).

**Checked:** 2026-10-27, at #1395 (the editor's Model page gained search with each match's provider; saving unchanged); 2026-10-25, at #1222 (configure and MCP add wait in the profile config queue); before that #1192; group pictures at #1191.

## Opening a Bot Chat

How Conduit finds a bot's one Bot Chat (the hidden session titled "Bot Chat"
in the bot's profile), makes it the first time, and opens it.

**Siblings:** a tap in the Bots list · a new bot's first open and its
introduction · a push or a call from a Bot Chat · a link, card or artifact
that names a bot · a widget, Shortcuts or shared-draft open of a Bot Chat (opens an existing chat only, by the lookup's row) · a last-chat restore that lands on a Bot Chat (resumes the saved row's stored id) · Hermes Desktop's Bot Chat open (same lookup, same title,
same stored-id open)

**Code**
- Open: `Conduit/Services/AppState.swift` (openBotChat, resolveAndOpenBotChat, createAndOpenBotChat, adoptWinningBotChat, openCanonicalBotChat, openNewBotChat, openLinkedBotChat)
- Lookup: `Conduit/Services/BotModeModels.swift` (BotChatLookupRow, BotChatResolver, BotChatTitleCollision), `Conduit/Services/HermesClient.swift` (findBotChatSession, createBotChatSession)
- Callers: `Conduit/Views/BotRosterView.swift`, `Conduit/Services/AppState.swift` (routeBotOwnedNotification, the push and call route), `Conduit/Services/AppState.swift` (openWidgetConversation), `Conduit/Services/AppState+WidgetLaunch.swift`

**Rulings**
- One chat per bot, found by its title on the bot's profile; a lookup that fails, or comes back empty while the roster still names a chat, never makes a new one (Desktop's rule).
- A chat Conduit makes is opened by its stored id, as Desktop does: Hermes resumes a chat by its stored key and answers 4007 for a runtime id. Opening the runtime id failed the open, so a new bot's first message went to a chat Conduit didn't have open and was gone on the way back (2026-10-26, a tester's report via Eric, #1300). A create that names no stored id is found by its title, which has just landed, and that row is opened; the runtime id is never resumed.
- A title collision while making the chat adopts the chat that won instead of making a second one.

**Open gaps**
- The new-bot fix (#1300) was read from Conduit's and Hermes' code, not reproduced on a device; a tester confirms it on the next build.

**Checked:** 2026-10-26, #1300.

## Bot mentions and teammate messages

How the user brings another bot into a chat, and how bots' messages to each
other read in it.

**Siblings:** the @ list while typing · Mention a Bot in the composer's + menu ·
chats, project chats and Bot Chats (the chat's own bot is left out) · group
rooms (their own @ list and recipient picks) · the note that tells the bot
who each tag is · a teammate's delivery in the chat ("Message from Atlas") ·
the bot's folded reply to it ("Replied to Atlas") · the same notes in a saved
chat's copy · the sender's step ("Messaged Atlas") · the Live Activity's tool line ·
Hermes Desktop's bot chat · chat list previews and quotes · Read Aloud and live voice ·
the bot's SOUL messaging section · README.md's bots line

**Code**
- Tags and the note to the bot: `Conduit/Services/BotMentions.swift`, `Conduit/Services/GroupChatModels.swift` (MentionAutocomplete)
- Composer: `Conduit/Views/Components/ComposerBar.swift` (mentionCandidates, attachmentButton), `Conduit/Views/Components/GroupRoomComposer.swift`
- Teammate messages: `Conduit/Services/BotTeammateMessages.swift`, `Conduit/Views/ChatView.swift` (TeammateMessageNote, TeammateReplyNote, SettledToolCardContent.stepTitle, runningToolTitle), `Conduit/Views/ChatRowState.swift` (teammateReplies, botLabels), `Conduit/Views/ChatActivityRows.swift` (ChatStepSubject, ChatWorkingLine.currentToolTitle), `Conduit/Views/ChatRowDisclosure.swift` (how the notes open), `Conduit/Views/OfflineChatTranscriptView.swift` (a saved copy's rows and their disclosure)
- Previews, quotes and speech: `Conduit/Services/PreviewText.swift` (strip), read by the chat list and spoken previews
- Tool categories: `Shared/Widgets/HermesTurnActivity.swift`, and its twin, `notifier/live_activity.py` (`tool_category`, notifier #338)
- The messaging protocol a bot is born with: `Conduit/Services/BotManagement.swift` (BotSoul)

**Rulings**
- A tag is sent as typed; Conduit only adds a note naming the teammate, and the bot sends with its own `message_agent` tool. Nothing is delivered from the phone (upstream Desktop's mention middleware).
- Mention a Bot inserts the same tag the @ list does, at the end of the draft (2026-10-24, #1181, Eric asked for an easier way to tag another bot).
- A user turn signed "Message from 🤖 Name", "Message from Name (@handle)" or "[Message from agent 'name']" is a teammate's delivery and reads as a note with the bot's face, its text one tap away. An unsigned "Message from Name: …" stays the user's text, unlike Desktop (2026-10-24, #1181).
- A `message_agent` call, or a terminal `hermes -p name chat … -q "Message from …"` run, reads as "Messaged Name" (2026-10-24, #1181).
- A step's subject line prefers a `message` field after the usual keys, for every tool, so a delivery shows what was said (2026-10-24, #1181).
- `message_agent` is a messaging tool on the Live Activity, in both the app's and the plugin's category lists (2026-10-24, #1181, notifier #338).
- A delivery previews as "Atlas: what it said" wherever `PreviewText` reads it (the chat list, spoken previews), and its body renders as Markdown. A quote is taken from the opened note's text, so it carries no signature. Read Aloud and live voice speak replies, never a delivery, so they need nothing (2026-10-24, #1192).
- The bot's replies to a delivery it didn't ask for fold under "Replied to Atlas" until the user next writes; a delivery answering the bot's own `message_agent` doesn't fold, and a reply still streaming stays open (upstream `dispatchedTo`, 2026-10-24).
- A terminal or `process` delivery's step shows the message, not the command, and the teammate's answer from the output as a note under it; a failed send (an error or non-zero exit) stays a plain tool step (2026-10-24).
- The working line says "Messaging Atlas…" while a delivery runs. The Live Activity keeps "Sending a message": it carries only a tool category, never names, by design (2026-10-24).
- A signature is read from the first 320 characters, so a message of any length is still a delivery; tool calls past 64 KB aren't scanned. A signed name may contain "(" ("Atlas (v2)") (2026-10-24).
- A "Messaged" step names the bot from the roster, and redraws when the roster loads (2026-10-24).
- Group rooms have no Mention a Bot item: their recipient picks do the same job (2026-10-24).
- A delivery's note and a folded reply open and close like every other row: the scroll engine hears first, so the tapped row stays put, and the choice outlives the row being rebuilt (2026-10-25, Eric's report: opening either one froze the app until iOS ended it).

**Open gaps**
- None known.

**Checked:** 2026-10-25, at #1259.

## Links in messages

A tap on a link in a reply opens it, the first time, wherever the reply is
drawn until a touch mounts its text view.

**Siblings:** chats, project chats and Bot Chat (one chat view) · group rooms ·
VoiceOver and Switch Control (text view always mounted) · Voice Control and Full
Keyboard Access (the text view mounts and lays out when they ask for the
reply's elements) · long-press Open Link · file paths, linked to the Folder
(Workspace files) · LAA Brain/HQ notes, linked to Doc (1:1 chats, All Staff and
groups; Mac and iPhone) · the app's Drive addresses (`hortensia://drive`,
`laa://drive`), linked to Drive (1:1 chats and All Staff; Mac and iPhone)

**Code**
- Drawn until touched, mounted on touch: `Conduit/Views/Components/SelectableTextView.swift` (drawsUntilTouched, SelectableTextViewHostView.hitTest and accessibilityElements, mountTextViewForTouch)
- File paths: `Conduit/Views/Components/SelectableTextView.swift` (bridge), `Conduit/Services/WorkspaceFiles.swift` (WorkspacePathLinks), `Conduit/Services/ConduitAppLink.swift` (file), `Conduit/Services/AppState+Workspace.swift` (absoluteWorkspacePath, revealWorkspaceFile)
- Test: `ConduitTests/DrawnTextLinkTapTests.swift`
- LAA Brain/HQ notes → Doc: `Conduit/LAA/Chat/LAAChatDocLinks.swift` (recognition, refusal, Markdown linking, Doc resolution), `Conduit/LAA/Chat/LAAChatDocLinkTouch.swift` (44 pt tap band, heading scroll), `Conduit/LAA/Groups/LAAGroupChatMentions.swift` (presenting, linkingMarkdown), `Conduit/LAA/Chat/LAAChatPresentation.swift` (LAAGroupMemberMessage), `Conduit/ConduitApp.swift` (openURL), `Conduit/LAA/Search/LAASearchRouter.swift` (openDoc), `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`, `Conduit/LAA/Brain/LAABrainView.swift` (openDocTarget), `Conduit/LAA/Brain/LAABrainNoteView.swift` (remote HQ), `Conduit/LAA/Design/Transcript/LAAFileLinks.swift` (decorated); test `ConduitTests/LAAChatDocLinkTests.swift`
- LAA Drive addresses → Drive: `Conduit/LAA/Chat/LAAChatDocLinks.swift` (LAAChatDriveLinks, LAAChatLinks), `Conduit/LAA/Groups/LAAGroupChatMentions.swift`, `Conduit/LAA/Chat/LAAChatPresentation.swift`, `Conduit/ConduitApp.swift` (openURL → LAAWorkLinkRequest), `Conduit/LAA/Assets/LAAAssetsView.swift` (openWorkLink); test `ConduitTests/LAAChatDriveLinkTests.swift`
- Surfaces that draw until touched: `Conduit/Views/ChatView.swift`, `Conduit/Views/GroupChatView.swift` (selectableTextDrawsUntilTouched)

**Rulings**
- The touch that mounts a reply's text view is routed to it laid out, so it finds the link under the finger; a link never needs a second tap (2026-10-26, #1303, carried in #1311).
- A file path in a reply is a `conduit://file` link, drawn as a link, that opens the Folder at that file; only inside the app (2026-10-27, #1399).
- LAA: a Brain or HQ note a chat message names (file URLs and paths under the home folder's Brain or hq, or vault-relative Brain/HQ paths, with a heading fragment) is a `laa://doc` link in the accent colour with a 1 px underline and a 44 pt tap band, and opens that note in Doc at the heading; traversal, hidden parts, other folders and non-Markdown files keep their old route, web pages still open in the browser, and staff mentions stay plain. Only inside the app (owner, 2026-12-04, feat/chat-file-link-to-doc-20261204).
- LAA: a bare `hortensia://drive?…` or `laa://drive?…` address in a 1:1 chat or All Staff message is a link (file name or 「Google Drive」 in a code span, with Drive's glyph) that keeps the address as written (account, id, path, kind); a Markdown link to one keeps its label. A tap opens that item in the app's Drive, never Google's web page (2026-12-08, laa/chat-drive-links-20261208).

**Open gaps**
- None known.

**Checked:** 2026-12-08, laa/chat-drive-links-20261208 (Chat and All Staff Drive direct links; `LAAChatDriveLinkTests`); 2026-12-04, feat/chat-file-link-to-doc-20261204 (LAA Brain/HQ notes open in Doc); 2026-10-27, #1399 (file paths); #1311 (carries #1303; Voice Control and Full Keyboard Access in Siblings).

## Markdown lists in messages

How a reply's lists read: numbering, loose lists, and the same list in every
view that draws Markdown.

**Siblings:** chat bubbles (block views and prose runs) · very long replies
(chunked) · selection and Copy · group rooms · tool results · call job cards ·
Read Aloud and live voice read-back · chat list previews and quotes

**Code**
- Parser and block views: `Conduit/Views/Components/MarkdownText.swift` (MarkdownParser, MarkdownList, MarkdownSelectionFormatter)
- Prose runs: `Conduit/Views/Components/MarkdownProseRun.swift` (shared list and marker gaps from MarkdownRichMetrics); hosted parity: `ConduitTests/ChatTypographyTests+ProseRuns.swift`
- Long replies: `Conduit/Views/Components/MarkdownLargeDocument.swift` (splitListItems; LargeStreamPromotion while streaming), `Conduit/Views/Components/MarkdownLargeDocumentView.swift`, `Conduit/Views/Components/StreamingText.swift` (largeStableChunks)
- Selection: `Conduit/Views/Components/MarkdownSelectionCoordinator.swift`
- Copy response (copies the source): `Conduit/Views/ChatView.swift` (copyResponse)
- Other surfaces drawing MarkdownText: `Conduit/Views/GroupChatView.swift`, `Conduit/Views/ToolResultViews.swift`, `Conduit/Views/LiveVoiceCallJobs.swift`
- Spoken text (source lines, not parsed blocks): `Conduit/Voice/VoiceReadBack.swift`, `Conduit/Voice/SpokenTextFilter.swift`
- Previews and quotes: `Conduit/Services/PreviewText.swift`, `Conduit/Views/Components/ChatQuote.swift`

**Rulings**
- Ordered lists number as CommonMark and Hermes Desktop do: blank lines between items keep one list (2026-10-23, #1168), and a list starts at its first item's number, so steps split by a code block carry on; a marker is one to nine ASCII digits, anything else is text (2026-10-23, #1175, Eric).
- Every view that draws a list reads the parsed block, so a numbering change is a parser change plus each renderer's marker; long replies bake ordinals into continuation chunks (#1168).

**Open gaps**
- Nested lists are flattened: an indented sub-list draws as its own list at the left edge.
- Read Aloud and live read-back speak the numbers as written, so "1. 1. 1." is spoken 1, 1, 1 while the screen draws 1, 2, 3.
- Copy response under a reply copies the Markdown source, so "1. 1. 1." copies as written while the screen draws 1, 2, 3; selection Copy matches the screen where the list is selectable text (prose runs, one text view).
- A list drawn as a block view (outside a prose run, e.g. under VoiceOver or next to a task list) keeps its number outside the selectable text, so selection Copy leaves the number out.
- A reply that grows past the large-document size while streaming is parsed per promoted slice, so a list cut at a slice boundary carries on from the number written on the slice's first item (right when numbered 1, 2, 3; restarts for "1. 1. 1.").
- A marker past two digits ("100.") can crowd its column in the block view.
- A single list item too big for one long-reply chunk is split into paragraphs that each repeat its number.
- A long reply's continuation chunks draw list items as paragraphs with the number baked in, so they lose the list's styled marker column.

**Checked:** 2026-11-27, laa/v2-design-textmax (an ordered marker's column grows with Dynamic Type instead of cutting "1." to "…"); 2026-11-24, BUS-504 (a prose run uses the same list and marker gaps as separately rendered blocks, including the LAA token values; numbering, Copy and spoken source unchanged); 2026-10-23, at #1175.

## Attaching files

Photos, camera shots and any other file go into the composer as
attachments, staged on the device and sent with the next message.

**Siblings:** chat composer (chats, project chats, Bot Chat) · the full
editor · group rooms · the composer's text field (pasted pictures, files
dropped on it) · README.md's feature list

| Way in | Chat composer and its full editor | Group room and its full editor |
|---|---|---|
| Attach › Camera, Photo Library, Document | yes | yes, with a plugin that stores room files |
| A picture pasted in the field | yes, one picture | no |
| Files dragged onto the chat, the room, the field or the full editor | yes | yes, with a plugin that stores room files |

**Code**
- Staging and its limits: `Conduit/Views/Components/ComposerAttachments.swift` (AttachmentSizeLimit, AttachmentTypePolicy, AttachmentStaging's stageCopy and finishStaging)
- Dropped files: `Conduit/Views/Components/AttachmentDrop.swift` (AttachmentDrop, attachmentDropTarget), `Conduit/Views/ChatView.swift` and `Conduit/Views/GroupChatView.swift` (the drop targets), `Conduit/Services/AppState.swift` (dropIntoComposer, dropIntoRoomComposer), `Conduit/Views/Components/ComposerFullEditor.swift` (onDropFiles)
- Chat composer: `Conduit/Views/Components/ComposerBar.swift` (attachmentButton, handleDocumentSelection, handleDroppedFiles, handlePastedImage), `Conduit/Views/Components/ComposerPasteTextView.swift` (paste(itemProviders:), onDroppedFiles)
- Group rooms: `Conduit/Views/Components/GroupRoomComposer.swift` (attachButton, importDocuments, importDroppedFiles, finishImport)
- Tests: `ConduitTests/ComposerAttachmentPolicyTests.swift`, `ConduitTests/ComposerPasteTextViewTests.swift`

**Rulings**
- Every way in stages the same way: copied into the staging folder, size checked against the device's limit before it is read, images providers can't read re-encoded as JPEG, and anything left out named in the composer's notice. Nothing is sent until the user presses Send (2026-10-28, #1411).
- A drop attaches files and leaves the rest: words dragged from another app go into the draft only when dropped on the field, and a link stays a link. Text counts as a file only when it comes as a named file. One picture dropped or pasted on the field keeps the picture paste; several items, or any other file, are staged like picked documents (2026-10-28, #1411, from #1408).
- A locked chat composer takes no drop, as its Attach menu is off then; a room on a plugin that can't store its files says what fixes it, as its Attach menu does (2026-10-28, #1411).
- A dropped folder is taken but not attached: the composer's notice names it and says to drop the files inside. Files dropped with it still attach (2026-10-28, #1422).

**Open gaps**
- A dropped folder's files aren't attached for the user; they drop the files themselves.

**Checked:** 2026-10-28, #1422 (folder drops say why they aren't attached).

## A chat while it opens

A chat that's opened again shows what it had at once, while Hermes sends
the rest, instead of a blank chat.

**Siblings:** chats and project chats · Bot Chat · group rooms · a cold
launch and a chat picked in the saved Chats list (the same read-only copy) ·
iPad and Mac windows (the same chat view) · Settings' Data handling caption ·
Watch and CarPlay (not needed: neither shows a transcript)

| Opening | Shows while it loads | Kept |
|---|---|---|
| A chat or project chat | its saved copy (newest 120 rows) | on the phone, the last 20 chats left per dashboard and profile; the last 8 read or saved also in memory |
| A Bot Chat | the copy kept when it was left (after a `/new`, the compacted chat as it showed) | in memory, per dashboard and bot, one per bot, up to 120 rows |
| A group room | the events it had | in memory, per dashboard and room, up to 400 events, until the room leaves the list |
| A chat never opened | nothing, as before | not applicable |

**Code**
- Chats: `Conduit/Services/AppState.swift` (performSessionOpenNotingRefusal, presentSavedCopyWhileOpening, recordOfflineChatCopy), `Conduit/Services/OfflineChatCache.swift` (loadTranscript, keptTranscripts), `Conduit/Views/OfflineChatTranscriptView.swift`, `Conduit/Views/ChatView.swift` (the copy's overlay)
- Bot Chat: `Conduit/Services/AppState.swift` (keepBotChatCopy, presentKeptBotChatCopy, keptBotChatCopies)
- Group rooms: `Conduit/Services/AppState.swift` (openGroupRoom, parkActiveRoomSend, keptRoomReplays)
- Tests: `ConduitTests/OfflineChatCacheTests.swift`, `ConduitTests/GroupChatSessionSafetyTests.swift`
- LAA employee opening: `Conduit/LAA/Chats/LAAEmployeeChatPreviewModel.swift`, `Conduit/Services/WidgetLaunchCoordinator.swift` (eight-second employee deadline; other widget actions retain thirty seconds), `ConduitTests/LAAEmployeeChatPreviewTests.swift`, `scripts/laa/perf/`. The saved preview is isolated from live profile/session state; connecting it to the opening screen belongs to CHAT.

**Rulings**
- What shows while a chat opens is presentation only: it never enters the live transcript, so approvals, paging and resume never read it, and the live transcript replaces it wholesale (2026-10-27, #1404, Eric picked this over seeding the live transcript or keeping chat views alive).
- Copies are kept per dashboard and profile (Bot Chat: per bot), so another profile's history never shows (2026-10-27, #1404).

**Open gaps**
- A chat whose live transcript lands somewhere other than its newest row (an unread reply, a restored reading place) moves there at the handover.
- Bot Chat copies and group room events are memory only, so they don't outlive Conduit being stopped.
- Settings' Data handling caption says recent conversations are kept so Conduit opens straight to them while it connects. It doesn't mention reopening, because what's kept on the device hasn't changed.
- The first open of a chat after launch reads its file on the main thread (repeat opens come from memory); kept as is unless it shows in profiling (#1404).
- While the copy is up, VoiceOver reads its rows with no "opening" announcement; the header and composer say Conduit is connecting, as for a chat picked in the saved list (#1404).

**Checked:** 2026-10-27, #1404.

## Composer editor and text size

The LAA composer starts at one line, grows to eight and shows the
full-height editor control at every height (owner, 2026-11-12). Settings > Chat offers separate input and response text
sizes, each applied on top of the system's text size.

**Siblings:** chat composer · group room composer · both full editors ·
Settings > Chat · chat and group responses · Japanese input methods

**Code**
- Fields and IME composition: `Conduit/Views/Components/ComposerPasteTextView.swift`, `Conduit/Views/Components/ReturnKeyTextView.swift`
- Editors: `Conduit/Views/Components/ComposerBar.swift`, `Conduit/Views/Components/GroupRoomComposer.swift`, `Conduit/Views/Components/ComposerFullEditor.swift`
- Preferences and font scaling: `Conduit/Views/Components/ChatTypography.swift`, `Conduit/Views/AuxiliaryViews.swift`
- Tests: `ConduitTests/ComposerPasteTextViewTests.swift`, `ConduitTests/ComposerReturnKeyTests.swift`, `ConduitTests/ComposerFullEditorTests.swift`, `ConduitUITests/WidgetLaunchUITests.swift`

**Rulings**
- An unchanged binding revision never replaces the text or selection while an
  input method is composing. An intentional replacement or font change waits
  until marked text commits. Input and response sizes are independent.
- Focus follows the binding outside the SwiftUI update: becoming or resigning
  first responder runs on the next main-queue turn, coalesced, never inside
  `updateUIView` (2026-11-29, watchdog kill in build 2611291448).

**Open gaps**
- Simeji must be checked on a physical iPhone; the simulator cannot install it.
  The marked-text tests exercise the UIKit bridge but cannot reproduce every
  third-party keyboard behavior. Device steps: `docs/laa/COMPOSER-DEVICE-CHECKS.md`.

**Checked:** 2026-11-29, laa/composer-focus-hang (focus sync leaves the view update); 2026-11-12, worktree-agent-af8a4f32c5bd7c018 (expand control at every height in the chat and group composers); 2026-11-11, laa/s2-integ (LAA stage 2); 2026-10-29, d7e98a56 (LAA Task 08).

## Composer drafts

Unsent words, files and a quoted reply wait in the composer they were typed
in. The LAA build keeps drafts across app termination by dashboard, profile
and conversation. Local file attachments have protected, separate copies.

**Siblings:** chat composer (chats, project chats, Bot Chat) · New Chat ·
a saved copy's composer and its waiting message ("Sends when connected") ·
group rooms · the full editor · the notices that say where words went ·
the composer's Sending… while a send checks Hermes

While transport recovery owns the chat, a missing network path or exhausted
status-banner retries do not lock typing or the durable waiting message.
Sign-in refusal and explicit disconnect still prevent queueing. The latest
host-free connection timeline (60 events, 16 KiB maximum) is saved off the
main thread to Application Support/ConnectionDiagnostics/latest.txt for
read-only device-container recovery; the path records offline/metered/unmetered.

| Leaving by | Chat composer | Group room |
|---|---|---|
| Back, another chat, app termination | text, files and quote kept | text, files, quote and recipient picks kept |
| Another server | kept under the original dashboard | kept under the original dashboard |
| Send outcome not known | held for review; no automatic resend | pending message keeps its retry ID |
| Sign-out | dropped for that dashboard | dropped for that dashboard |
| The room disbanded or left the list | not applicable | retained on disk but no longer shown |

**Code**
- Durable drafts and send journal: `Conduit/Views/Components/ComposerDraftStore.swift`
- Chat composer and review: `Conduit/Views/Components/ComposerBar.swift`, `Conduit/Services/AppState+PendingSend.swift`, `Conduit/Services/OfflineChatCache.swift`, `Conduit/Models/PendingComposerSend.swift`
- Group drafts and idempotent retry: `Conduit/Views/Components/GroupRoomComposer.swift`, `Conduit/Views/GroupChatView.swift`, `Conduit/Services/AppState.swift`, `Conduit/Services/GroupChatModels.swift`
- Tests: `ConduitTests/ComposerDraftStoreTests.swift`, `ConduitTests/GroupChatSessionSafetyTests.swift`, `ConduitTests/OfflineChatCacheTests.swift`, `ConduitTests/AppStateChatResumeTests.swift`, `ConduitTests/AppStateForegroundLifecycleTests.swift`, `ConduitUITests/WidgetLaunchUITests.swift`

**Rulings**
- LAA replaces the memory-only and server-switch-clear ruling of #1185 with a
  protected persistent draft per dashboard and conversation. Sign-out still
  clears that dashboard's drafts (2026-10-29, Task 08).
- Before a chat message is sent, its content is journaled. A surviving entry
  means delivery is unknown, not necessarily failed. The user checks the chat
  and explicitly confirms delivery or restores the message; new words remain
  separate. A room retry retains its original event ID so Hermes can deduplicate
  it. Neither path automatically resends after a restart (2026-10-29, Task 08).
- A waiting message handed back is never automatically sent again. Sending…
  remains visible while the normal send checks Hermes (#1403).
- Room recipient picks survive relaunch. A pick that no longer names a room
  member remains visible and blocks sending until removed, preventing a
  message intended for one bot from reaching all bots (2026-10-29, Task 08).

**Open gaps**
- A waiting message left from an earlier run whose chat is gone still goes
  back into that chat's draft: the gone chats are only known for this run.
- A disbanded room's saved draft and staged copies remain until sign-out or
  later cleanup; the room cannot be opened to recover them.

**Checked:** 2026-10-29, d7e98a56 (LAA Task 08); 2026-10-27, #1403.

## A new chat that something waits on

Some actions start a chat and then put something in it: a message sent from
the empty canvas, a screenshot, a Hermes call setup prompt. The thing goes
into the chat that action created, never into another one that opened
meanwhile.

**Siblings:** the composer's send from the empty canvas · Ask Hermes About
Screen (the voice sheet's screenshot and a screen question) · Settings' Hermes
test call and watch prompts · a Classic voice conversation's fresh chat ·
New Chat and its focus · a widget's or Shortcut's New Chat · the /new command
· Pulse's Do it on an item from no chat (the `pulse` branch)

**Code**
- Creating the chat: `Conduit/Services/AppState.swift` (createNewSession and createAndReconcileSession return the chat they opened; startChatForComposerSubmission; startNewChat and focusNewChatComposer; prepareVoiceConversation)
- Screenshots: `Conduit/Services/AppState+ScreenQuestion.swift` (startChatForScreenshot, openScreenQuestion)
- Hermes calls: `Conduit/Services/AppState+HermesCalls.swift` (startHermesCallsChat)
- Widget and Shortcut launches: `Conduit/Services/AppState+WidgetLaunch.swift`
- Pulse's Do it, on the `pulse` branch only, so not in backticks: Conduit/Services/AppState.swift (startPulseNewChat), Conduit/Services/PulseFeed.swift (actOnPulseCard)
- Tests: `ConduitTests/SessionRenameTests.swift`; on the `pulse` branch, ConduitTests/PulseFeedTests.swift

**Rulings**
- What waits on a new chat goes in only when the chat createNewSession returned is still the one open. Another chat opened or created meanwhile (a voice action, a screen question, a notification) gets nothing. The message stays in the composer, the screenshot goes back or waits, and the user is told (2026-10-24, #941's review, #1191).
- New Chat focuses the composer only on the chat it made. A Classic voice conversation files and archives only its own new chat under Voice; a fresh one asked for fails when another chat took the screen.
- Pulse's Do it on an item from no chat starts a chat only when New Chat can start one at once, and puts the reminder only in the chat its own create returned, while that one is still open. The Pulse screen stays up until then, so a chat that didn't start leaves it there to say why (2026-10-25, #1240 on the `pulse` branch).

**Open gaps**
- A widget's or Shortcut's New Chat and /new put nothing in the chat, so they only report whether the open chat changed.

**Checked:** 2026-10-25, #1241 (Pulse's Do it, from #1240 on the `pulse` branch); main's code as at #1191.

## /new in a Bot Chat

`/new` (and `/reset`, `/clear`) starts a new chat, except in a bot's one
chat, which never forks: there it compacts the same chat instead, so the
bot starts from a summary with fresh context and the user stays in Bots.

**Siblings:** the composer's `/new` in chats and project chats (starts a new
chat) · Bot Chat (compacts) · a Bot Chat `/new` with attachments (refused,
the draft kept) · group rooms (no slash commands) · the notice the compaction
shows (says the chat compacts and keeps its memory and skills) · the `/help`
text and the slash suggestions' "Start a new conversation" (the general
command, still right outside Bot Chats) · "A new chat that something waits
on" (a Bot Chat's `/new` opens no chat, so nothing waits on one)

**Code**
- The guard: `Conduit/Services/AppState.swift` (activeChatIsCanonicalBotChat, isCanonicalForeverChatReset, executeSlashCommand's new/reset/clear case, the attachment refusal in performComposerSubmission)
- Tests: `ConduitTests/AppStateSessionCompressTests.swift`

**Rulings**
- A Bot Chat is one continuous conversation: `/new` there compacts it, whatever follows the command, and never opens a chat in Chats. Saved memory and skills stay (upstream Bot Mode's forever chat; 2026-10-26, #1310, issue #1307).
- The chat is a Bot Chat by positive evidence only: one of the chat's own ids is one this process registered when it opened the Bot Chat (a reopened one runs under a fresh runtime id), or the roster's canonical id. Without either, `/new` starts a new chat.
- With attachments, `/new` in a Bot Chat (title or not) is refused and the draft kept: a compaction carries no attachments, and the text is never sent to the bot.

**Open gaps**
- None known.

**Checked:** 2026-10-26, #1310.

## Composer Return key

The optional hardware-keyboard shortcut in Settings > Keyboard: with it on,
Return sends the composer message and Shift-Return starts a new line. It
is on by default on a Mac and off on iPhone and iPad (the LAA build: on
everywhere, owner 2026-11-23); the on-screen keyboard's Return key always
inserts a new line.

**Siblings:** the chat composer's inline field (chats, project chats, Bot
Chat; done) · the full editor, a chat's and a room's (done, #1394) · group
rooms' field (done, #1394) · the Mac, where the iPad app's text system
takes Return before the key presses reach the field (done, #1394: a Return
key command with priority over the text system) · iPad and iPhone with a
hardware keyboard (done, the same command, with the key-press route kept
for keypad Enter) · the Keyboard caption ("When on, Return sends and
Shift-Return starts a new line.", done, #1208) · the toggle's accessibility
hint (not needed, it already says the setting applies to hardware keyboards
only) · the two default footnotes, Mac on and iPhone/iPad off (not needed,
each states the default for its device) · the hardware-keyboards caption
(not needed, shown only off a Mac and already says the on-screen Return key
is unchanged) · a running dictation (done, #1315: Return stops it; the
Keyboard caption is unchanged, as it describes the option)

**Code**
- Policy: `Conduit/Views/Components/ComposerReturnKey.swift` (ComposerReturnKey)
- LAA Catalyst uses the same Mac keyboard default as the iPad app running on Mac.
- Key handling: `Conduit/Views/Components/ReturnKeyTextView.swift` (ReturnKeyTextView: the Return key command and pressesBegan; ReturnKeyTextEditor, the field rooms and the full editor use)
- Chat composer: `Conduit/Views/Components/ComposerPasteTextView.swift` (ImagePasteTextView), `Conduit/Views/Components/ComposerBar.swift` (submitFromReturnKey, the full editor's)
- Full editor: `Conduit/Views/Components/ComposerFullEditor.swift`
- Group rooms: `Conduit/Views/Components/GroupRoomComposer.swift` (field, submitFromReturnKey)
- Settings: `Conduit/Views/AuxiliaryViews.swift` (ComposerReturnKeySettings)
- LAA Work's field and its full editor: `Conduit/LAA/Work/LAAWorkComposer.swift` (submitFromReturn)
- Tests: `ConduitTests/ComposerReturnKeyTests.swift`, `ConduitTests/LAAStopgapTests.swift`

**Rulings**
- LAA (owner, 2026-11-23): Return sends and Shift-Return starts a new line in Chat and in Work's
  field on every device, so the option starts on everywhere; Return while the IME holds marked
  text confirms the conversion and never sends. The on-screen keyboard keeps its newline.
  With the option on, Shift-Return is the view's own newline (a Shift key command, and the same in
  pressesBegan) instead of a press handed to the text system.
- The caption describes the option, not current behaviour, because the
  option starts off on iPhone and iPad (2026-10-24, #1208, review of #1190).
- While dictating, Return does what the Stop in Send's place does: stops
  the dictation, or calls off one still coming up, and sends nothing. The
  next Return, once the words are in and Send is back, sends (2026-10-26,
  #1315, see Send while dictating).
- Every composer takes the option, the full editor included: Return there
  sends like its Send button, and Shift-Return starts a new line (2026-10-27,
  #1394).

**Open gaps**
- Not yet checked on a Mac or an iPad with a keyboard: the Return key
  command sending, Shift-Return and the IME's Return still reaching the
  text, in chats, rooms and the full editor.

**Checked:** 2026-11-23, laa/stopgap-20261123 (LAA: Return sends from Work's field and Shift-Return adds a line on a Mac window against the Work fixture; Return confirming Japanese IME marked text kept the text and sent nothing, the next Return sent it; `LAAStopgapTests`, `ComposerReturnKeyTests`. The iOS Simulator does not deliver XCUITest's Return key, so Shift-Return has no UI test); 2026-10-27, #1394.

## A chat's last reply

Reading the newest reply in a chat without opening it, from the open chat's
transcript or else its saved history.

**Siblings:** the Send to Hermes Shortcut ("Wait for Answer") · live voice
calls reading a job's chat · the Watch's answer to a call from Hermes

**Code**
- Reader: `Conduit/Services/AppState.swift` (latestLiveVoiceThreadReply, latestLiveVoiceThreadReplyMessage, latestReplyTurn)
- Shortcut: `Conduit/Intents/SendToHermesIntent.swift` (ShortcutReply.mayBe), `Conduit/Services/AppState+ShortcutSend.swift`
- Live calls: `Conduit/Voice/VoiceBackgroundJobs.swift` (latestThreadReply)
- Tests: `ConduitTests/ShortcutSendTests.swift`

**Rulings**
- Only the Shortcut has to tell a new reply from the one before it. Its row ids decide first, then the user's message each reply answers (this run's against another), and the wording last (2026-10-24, #1185).
- Voice calls and the Watch use only the reply's text (2026-10-24, #1185).

**Open gaps**
- The same message sent twice and answered in the same words, read once from saved history and once from the open chat, still can't be told apart.

**Checked:** 2026-10-24, at #1185; a Shortcut send's failed try counted even when its text repeats the banner at #1191 (#1056 review).

## Following the latest message

Whether a transcript keeps itself at the newest message as replies and
events arrive, or stays where the user scrolled to read, and where a long
reply stops.

**Siblings:** chats, project chats and Bot Chat (one scroll engine) · group
rooms · a delegate agent's live tail sheet · the jump-to-latest button · how
much history an open transcript keeps · opening a chat with an unread reply ·
Settings > Chat's Long replies switch and captions (shared by Sync across
devices)

**Code**
- Chats: `Conduit/Services/ChatScrollEngine.swift` (pin, pinWasOverwritten and pinHoldDuration, replyHoldOffset, replyStartLandingRequested, landAtReplyStartIfPending, ChatReplyStartPreference, checkForBlankViewport, scheduleBlankViewportCheckDuringLiveTurn and scheduleBlankViewportCheckWhileIdle; the same engine moves a browsing reader's offset in the pass that lands a prepend or a card's growth above them, see Cards drawn in web pages), `Conduit/Views/ChatScrollSurfaceLocator.swift` (the scroll view's size, read from its layer's bounds too), `Conduit/Views/ChatView.swift` (jumpToLatest, the send pulse arming the hold after taking the send's own row, the unread landing observer, transcriptScrollID, the live rows' reportsLiveRowFrame)
- Unread open: `Conduit/Services/AppState.swift` (performSessionOpenNotingRefusal, chatReplyStartLandingRequest, takeChatReplyStartLanding)
- Another device's message: `Conduit/Services/AppState.swift` (noteUserMessageElsewhere: one Hermes announces under a row id this chat doesn't show; its words decide only while this iPhone's latest send has no row id yet)
- Group rooms: `Conduit/Views/GroupRoomScrollFollow.swift` (GroupRoomFollow, replyStart, isBlank, GroupRoomScrollLocator's checkForBlankViewport), `Conduit/Views/GroupChatView.swift` (isFollowingLatest, landAtTop, jumpToLatestButton, transcriptScrollID)
- Delegate tail sheet (its own follow state and Latest button): `Conduit/Views/ChatSupportSheets.swift` (DelegateAgentTailSheet)
- Room history kept: `Conduit/Services/GroupChatModels.swift` (GroupRoomReplay tailWindow, retainedLimit), `Conduit/Services/AppState.swift` (the open and resync tail windows)
- Setting: `Conduit/Views/AuxiliaryViews.swift` (ReplyStartSettings), `Conduit/Services/AppState+SyncedPreferences.swift` (`app.stop_at_reply_start`)
- Tests: `ConduitTests/ChatScrollEngineTests.swift` (Blank viewport, with the keyboard's resize and the jump in a chat no turn runs in, Long replies stop at their start, An unread chat opens at its latest reply), `ConduitTests/ChatScrollHostedTests.swift` (the real ChatView: a long reply's stop, following to the end with Long replies off, and a long chat opening on its latest message; a failure lists every offset change since the scroll view was found and who wrote it), `ConduitTests/GroupChatModelsTests.swift`, `ConduitUITests/LAAChatSendScrollUITests.swift` (LAA: a send from a scrolled-up chat, keyboard up and from the full editor)

**Rulings**
- Only the user's own scroll leaves following, except a long reply's stop below. Being near the bottom (40 pt), the jump button or sending returns to it (chats: ChatScrollEngine; group rooms 2026-10-24, #1184). A send always shows the sent message, wherever the reader had scrolled, keyboard up or from the full editor: the send pulse reads the transcript with the send's row before it arms the hold, so the hold is never for the previous message, and the scroll view's size is read from its layer's bounds as well as its own, since SwiftUI sizes it through its frame, which the view's bounds never report: a composer that grows under a send (LAA's notices) shrinks the transcript, and a following chat pins its end again instead of leaving the sent message behind the composer (owner, 2026-11-12). A reply arriving alone never moves a browsing reader.
- SwiftUI can answer a pin with the offset it had before it (HostingScrollView.updateContext), and when nothing lays out afterwards no later pass pins again: a long chat opened on its first message while still following. So for 0.5 s after following moves the offset, an offset written back above it with no finger, momentum or jump is taken back once the current update has finished; taking it back does not renew the 0.5 s, so a writer that answers every pin is given up on. An offset moved later than that (VoiceOver, the keyboard) waits for the next layout, as before (2026-11-14, BUS-445).
- A reply longer than the screen stops at its start: following never pins past the bottom of the user's message it answers, and once the reply runs on, the reader is left browsing there. On by default, switchable in Settings > Chat (Eric, 2026-10-25, #1256, notifier issue 365). The LAA build defaults it off: an opened chat lands at its latest message and the composer (owner, 2026-12-01).
- The stop never moves the offset up: a reader already below the reply's start (back at its end, or a reply that outgrew the screen before its message was laid out) follows on to the end. It holds at the turn's start, not the answer text, because a turn's steps fold and their summaries arrive below that point (2026-10-25, #1256).
- What arms it: a send, a new user message from another device, and opening a chat that was unread, which lands at the start of its latest reply once its transcript is in. The jump button, the title tap, a jump to a question and a session switch disarm it (2026-10-25, #1256).
- Group rooms land a following transcript at the top of the first new member message, and stop following when it doesn't fit (2026-10-25, #1256).
- An open group room keeps a bounded tail: it opens on the last 200 events, and polling trims back to 200 once it holds 400 (2026-10-24, #1184).
- The delegate tail sheet always follows its end: it is a live log, not a reply to read (2026-10-25, #1256).
- A following chat whose lazy stack laid out no row on screen is built again, as reopening it would (#887, #971). The running turn's live rows and a send waiting on screen count as rows, so the check runs during a turn too: after a settled change, on a layout pass while live rows show, and when the rows' frames all go away; at most one rebuild every 2 s, whichever check asked, and a check due sooner waits that out. Group rooms do the same from their own row frames, checking when the content or window size changes while following, or their rows' frames all go away (2026-10-27, #1367, issue 1358).
- With no turn running nothing changes the transcript, so the same check also runs when the viewport's height changes (the keyboard) and after a jump to the latest message, one check at a time, while following (owner's blank transcript while typing, 2026-11-13; the cause was not reproduced, so this covers the path the check never ran on, not a confirmed fix).
- LAA: focusing the composer and the keyboard coming up go to the latest message only while following; a reader scrolled up stays where they are (owner, 2026-11-13).

**Open gaps**
- Group rooms have no "Load earlier messages", so history above the 200-event tail isn't reachable in the app.
- The Responding row reads the kept tail, so a discussion longer than 200 events (when opened, or after a trim) can lose it while a member still works.
- Trimming a busy room's tail moves rows above a reader scrolled to its top, once per 200 new events.
- Group rooms keep the scroll position by row id (ScrollViewReader), not by the chat engine's same-pass layout, so a follow can animate where a chat snaps.
- Opening an unread chat lands at the reply after its last user message, so one whose unread rows came without a new user message (a cron or background result after an already read reply) lands at that older reply, not at the newest row; a chat with no user message at all stays at the end.
- A chat restored on launch (Continue where you left off) keeps its saved place, unread or not.
- A browsing reader (a chat or a room) is never rebuilt under, so a blank screen there waits until they reach the bottom or reopen the chat.
- A group room that opens empty scrolls its first events to the end: that batch is usually the room's history arriving, which should open at its newest row, so only events after a row already seen land at a member message's start.

**Checked:** 2026-12-01, laa/speed-20261201 (the LAA build defaults Long replies off; Rulings); 2026-11-14, laa/chat-ui-next (an offset written back over a pin is taken back; Code, Tests, Rulings); 2026-11-14, 444be390 (the blank check runs on a viewport resize and a jump in an idle chat; LAA's typing jump keeps a scrolled-up reader in place; Code, Tests, Rulings); 2026-11-12, worktree-agent-af8a4f32c5bd7c018 (a send from a scrolled-up chat shows the sent message; Code, Tests, Rulings); 2026-10-27, #1367 (the blank viewport check counts live rows and runs during a turn, and group rooms have it too; Code, Rulings, gaps); 2026-10-26, #1313 (the stop stays armed, so a reader a shrinking row estimate clamps back to the bottom stops again instead of following the reply to its end; ChatScrollHostedTests in Tests); 2026-10-26, #1290 (the check for another device's message goes by row id; Code); 2026-10-25, at #1270.

## Reconnecting to Hermes

How the chat connection comes back after it drops, and when it tries at
once instead of waiting out its backoff.

**Siblings:** a socket that closed (handleDisconnect) · the network path
changing · someone waiting by voice (a call's request, CarPlay back on
screen) · CarPlay, locked, Watch and CallKit calls with the app in the
background · a failed sync's retry · the backoff itself · Repair Connection
and the failure's red line (the composer, a group room's composer, the top
of Chats) while the retries run

**Code**
- Reconnects: `Conduit/Services/AppState.swift` (handleDisconnect, scheduleReconnect, scheduleReconnectAfterFailedSync, networkPathChanged, reconnectNowForWaitingVoice, recoverTransportForCarPlayIfNeeded, handleCarPlaySceneWillEnterForeground, checkQuietTransportOffScreen, clientForVoiceRequest)
- Repair while the retries run: `Conduit/Services/AppState.swift` (automaticReconnectArmed, connectionFailureIsSettling, showsConnectionRepair, shownErrorMessage), `Conduit/Services/ConnectionFailure.swift` (clearsOnItsOwn), `Conduit/Views/Components/ComposerBar.swift` (stateNotice), `Conduit/Views/Components/ComposerUpdates.swift`, `Conduit/Views/Components/GroupRoomComposer.swift`, `Conduit/Views/V2/V2ChatsView.swift` (connectionRepairCard)
- A call's requests: `Conduit/Services/AppState.swift` (voiceBackgroundJobSupervisor's backend), `Conduit/Services/AppState+SpokenApprovals.swift` (respondToApprovalByVoice, respondToClarifyByVoice)
- Network path: `Conduit/Services/PowerPolicy.swift` (pathSatisfied), `Conduit/Services/HermesClient.swift` (networkPathChanged, the ping of an open socket, checkLiveness)
- Tests: `ConduitTests/ReconnectBackoffTests.swift` (the Repair-while-retrying tests too), `ConduitTests/CarPlayTransportRecoveryTests.swift`, `ConduitTests/HermesClientTests.swift` (the liveness check)

**Rulings**
- A reconnect that skips the backoff needs a usable network path: without one no attempt can work, and the path coming back reconnects at once anyway. A drop mid-reply and someone waiting by voice both check it (#1060; #846 follow-up, #1191).
- The network path changing reconnects at once without reading the path: it runs before the path monitor holds the new one, so a check there would stall recovery for the whole backoff (#1191).
- Someone waiting by voice skips the backoff but keeps its count, so one request after another against a gateway that is down doesn't reset it (#1060).
- The path change's ping of an open socket waits while a large frame (a picture) is still being written: its pings can't be answered in time and would close a working socket. A path that really died fails the write (2026-10-25, #1268).
- A call's request to Hermes made while Conduit is off screen (CarPlay, a locked phone, a Watch call, a call from Hermes; every voice mode, spoken approvals and answers included) first pings a socket that has been quiet 30 s, as the phone coming on screen does: iOS may have held Conduit suspended until the car or the call woke it, and a socket that died then still looks open. Starting, titling and cancelling a call's jobs count, and so does asking whether a chat is busy before its turn. One that doesn't answer in a keepalive ping's 10 s (a relayed path can be slow off screen without being dead) is closed and the request waits for the reconnect, as after any drop. Before, GPT-Live started from CarPlay ran (it starts over HTTP) while every request it handed Hermes waited on the dead socket until it timed out (2026-10-27, #1382, from #1362).

- LAA build: a reconnect to the same server no longer waits for the Bot Mode roster before the chat sync when this process
  already holds a verified roster; the fresh read runs beside the sync (owner, 2026-11-14: 「チャット画面に行った時に
  最初の読み込み速度が遅い」; Mac timeline before: roster 3.24 s of 5.19 s to Chat ready). A cold launch, an empty
  roster or a new server still waits, so the resume decision keeps its evidence.
- The LAA preserve-current socket path replays missed frames when a valid prior cursor and contiguous replay are available. Other reconnect flows retain durable reconciliation; see LAA employee chat connection and composer.
- LAA ruling (2026-12-09, req_6fac9cf7a12e): a failed attempt the retries usually get past (the path dropped, stalled or had no name for a moment, the WebSocket open timed out, the dashboard was restarting: `clearsOnItsOwn`) settles while a retry is on its way (timer armed, readiness probe out, or connecting) with retries left (the three `isRecoveringConnection` counts) and a usable path: Repair Connection and the failure's red line wait, and the status says Reconnecting…. Owner: the iPhone chat showed a red 「接続を修復」 on failures that cleared on their own; the dashboard logs for 2026-12-07..09 show 63 of the iPhone's 327 WebSocket tickets never opened a socket, 54% of those reconnected on their own within 30 s and 86% within 2 minutes, while the dashboard answered in milliseconds (history page 5–18 ms, upgrade 1–11 ms, over Tailscale Serve too). A failure the user must fix (address, certificate, credentials, sign-in) shows Repair at once, and so does any failure once the retries give up, stop (Repair taken over or dismissed) or lose the path. Another error set meanwhile is never held back.

**Open gaps**
- `recoverTransportForCarPlayIfNeeded(immediately:)` still reconnects at once without a path check (CarPlay connecting only).

**Checked:** 2026-12-09, laa/call-continuity-20261209 (Repair and the red line wait while the retries run; ReconnectBackoffTests); 2026-11-25, laa/v2-chat (LAA preserve-current replay and durable fallback, source checked); 2026-11-14, 86b5e1b6 (laa/app-final): the LAA reconnect reads the roster beside the sync; 2026-10-27, #1382 (a call's request off screen checks a quiet socket first); 2026-10-25, at #1268; 2026-10-24, at #1191.

## Native sign-in browser

The browser a native (PKCE) dashboard sign-in opens in, and the Private
sign-in page switch that makes it start fresh.

**Siblings:** the sign-in screen's Advanced card (Add a dashboard) ·
Repair's Sign In to Reconnect · Settings' Sign In Again · the saved
dashboards screen · the switch's captions in 13 languages · the embedded
browser sign-in (AuthWebView, a different flow) · the bot MCP sign-in
browser (separate)

**Code**
- Browser and setting: `Conduit/Services/NativeOAuth.swift` (NativeOAuthBrowserPreference, NativeOAuthSignInSheet, WebAuthenticationPresenterViewController, NativeOAuthLoginModel.run)
- The switch: `Conduit/Views/Login/LoginScreens.swift` (PrivateSignInPageToggle, advancedFields)
- Error shown when the page fails: `Conduit/Services/ConnectionFailure.swift` (ConnectionFailure.signInPageFailed, ConnectionFailureClassifier.classify), `Conduit/Services/ConnectionSetupFlow.swift` (repairPath: a failed page goes to the staged test)
- Repair and Sign In Again: `Conduit/Views/ConnectionSetupForm.swift` (repairReviewFooter, settingsSignInAgain), `Conduit/Views/ConnectionSetupView.swift` (repairSignInSheet), `Conduit/Services/ConnectionRepair.swift` (ConnectionRepairSignIn.mayOpenNativeSignIn, showsPrivateSignInSwitch)
- Saved dashboards screen: `Conduit/Views/Login/LoginScreens.swift` (LoginDashboardsScreen.mayOpenSignInPage)
- Tests: `ConduitTests/ConnectionRepairTests.swift` (testPrivateSignInSwitchShowsOnlyWhereSignInCanBeNative, testRepairRoutingStartsNearTheClassifiedProblem), `ConduitTests/ConnectionFailureTests.swift` (testNativeSignInBrowserFailureClassifiesAsSignInPageFailed, testNativeSignInFailuresNeverClaimBadCredentials)
- Embedded browser sign-in: `Conduit/Views/LoginView.swift` (AuthWebView)
- Bot MCP sign-in, its own browser: `Conduit/Views/BotCapabilitiesView.swift` (BotMcpBrowserView)

**Rulings**
- A native sign-in that opens the sign-in page opens it in an ASWebAuthenticationSession, not ephemeral by default, so the provider's page can remember the account between sign-ins. iOS asks "Conduit wants to use … to sign in" before a non-ephemeral session opens. Hermes accepts only a loopback redirect, so the code still arrives through the loopback listener and Conduit closes the browser itself (2026-10-26, #1329).
- Private sign-in page makes each new browser session ephemeral, so a sign-in that opens the page shows every way the provider offers (a login code as well as a passkey) and can pick another account. It doesn't skip a saved grant: NativeOAuthLoginModel.run signs in with one without opening the page (2026-10-26, #1329).
- The switch, with the caption for its setting inside its label, shows only where a native sign-in can start: the sign-in screen's Advanced card; Repair's Sign In to Reconnect and Settings' Sign In Again when the test's sign-in is native or a choice the capability check may still send to Safari, never when it is the embedded browser, which doesn't read it; and the saved dashboards screen while a row signs in without a saved password, since that row's discovery decides native or embedded browser on the tap (a list of password dashboards never shows it). Each place has its own accessibility identifier (2026-10-27, #1329, Eric).
- A browser that fails or doesn't start reports "The sign-in page couldn’t open" through the sheet's error; only the user closing it is a cancellation, and a closed browser never reopens. Repair's Sign In to Reconnect and Settings' Sign In Again classify it as ConnectionFailure.signInPageFailed and show that message above their sign-in button, not the generic connection failure. Their other native sign-in failures classify too: an HTTP status as at provider discovery (a 401 or 403 is never bad credentials), a malformed answer as an unexpected response (2026-10-27, #1329, #1343).

**Open gaps**
- To switch accounts on a dashboard with a saved grant, sign out first; the switch alone keeps the grant.
- Whether the session shares MobileSafari's own sign-in depends on iOS; in simulator testing with Pocket ID it kept only its own session.

**Checked:** 2026-10-27, at #1343, carrying #1329.

## Dashboard sign-in redirects

When an auth proxy in front of the dashboard (an oauth2-proxy-style edge,
a Cloudflare Access gate) sends a dashboard request to sign in instead.

**Siblings:** the hidden dashboard page · requests sent without it
(background requests and file downloads) · the background session's
redirect rule · the dashboard socket's handshake · the login screen's
signed-in check

**Code**
- The decision: `Conduit/Services/DashboardSignInRedirect.swift` (isSignIn, redirectIsSignIn, isSignInPath)
- Page: `Conduit/Services/DashboardTicketBridge.swift`
- Requests: `Conduit/Services/DashboardBackgroundRequests.swift` (the redirect rule and a returned redirect), `Conduit/Services/DashboardFileDownload.swift`
- Socket: `Conduit/Services/DashboardWebSocketSession.swift` (DashboardSocketHandshakeError.failure)
- Login: `Conduit/Views/LoginView.swift` (isSignedInDashboardPage)
- Tests: `ConduitTests/DashboardProxySignOutTests.swift`

**Rulings**
- One decision for the page, the requests and the socket: any web address on another origin is sign-in, and on the dashboard's own origin only a sign-in page is (#731 follow-up, #1191).
- The dashboard's own host moving from http to https, on https's port or the dashboard's own, counts as its own origin; another port on that host is another origin (#1191).
- A handshake redirect is never followed, so the ticket never goes along.

**Open gaps**
- The background session's redirect rule and the login screen's signed-in check compare origins strictly, without the http to https allowance: such a redirect comes back as the response (and is judged by isSignIn there), and the login screen with a dashboard saved on http behind a TLS edge hasn't been checked.
- The hidden page doesn't follow that upgrade either: its navigation policy cancels an http to https move to an ordinary page as a failed load (no longer as sign-in), so a dashboard behind a TLS-forcing edge must be saved on https. Following it would take the page's landing and script-message checks and the socket off the saved origin, so it was left as is (#1191 review).

**Checked:** 2026-10-26, #1247 (the hidden page's deinit removes its script handler on the main actor); 2026-10-24, at #1191.

## Skill and tool switches

The installed skills' and toolsets' switches in Settings > Capabilities, and
the lists they sit in.

**Siblings:** installed skills and toolsets (AppState) · the catalog, tool
counts, backends, MCP servers and plugins (CapabilitiesStore) · the Skills
and Tools tabs · the bot editor's skills, tools and MCP lists (see Bots:
create and edit) · the skill, toolset and catalog skill detail pages · the Kanban
task composer's skill picker · the Capabilities captions ("Changes apply
to new sessions."; no other behavior text describes these lists)

**Code**
- Installed lists and switches: `Conduit/Services/AppState.swift` (loadCapabilities, toggleSkill, toggleToolset, capabilityLoadGeneration, capabilitiesOwner, currentCapabilitiesOwner, capabilitiesAreCurrent, capabilityRowsAreCurrent, retireCapabilitySnapshot, CapabilitySnapshotOwner, CapabilityDetailScope, CapabilityLoadPolicy), `Conduit/Services/CapabilityToggleWrites.swift`
- The rest of the page: `Conduit/Services/CapabilitiesStore.swift` (configure, serves)
- Views: `Conduit/Views/CapabilitiesView.swift`, `Conduit/Views/Capabilities/CapabilitySkillsTab.swift`, `Conduit/Views/Capabilities/CapabilityToolsTab.swift`, `Conduit/Views/Kanban/KanbanTaskComposerView.swift` (KanbanSkillsPickerSheet)
- Tests: `ConduitTests/KanbanTests+Capabilities.swift`, `ConduitTests/KanbanTests.swift` (CapabilityLoadPolicy)

**Rulings**
- A list read that started before a switch was flipped commits nothing, in AppState and in CapabilitiesStore alike (#867; AppState's lists at #1191).
- Switches reach Hermes one after another in the order flipped, since each rewrites one config.yaml. A failed write puts back what Hermes last confirmed only when no newer flip of that switch is on its way, and a flip a newer one replaced reports no failure (#868 follow-up, #1191).
- The installed lists belong to a dashboard, its bridge and a profile, not a profile name: two dashboards can both have "default". Another dashboard's rows never show, act or seed a picker, a dashboard switch clears them, and Turn All On/Off stops once the list it started from isn't the one showing, and a pushed detail page reads its skill or toolset again once Capabilities points at the new dashboard and profile; a catalog skill's page keeps to the one it was opened for and shows only its name and description after a switch (2026-10-24, #1005, #1219; Eric approved the #1005 fixes).
- Switches, the store's other config-changing writes and the bot editor's writes wait their turn with every other profile config save (Profile config saves), so a settings GET→PUT can't put a flip back (2026-10-24, #1222).

**Open gaps**
- AppState's list reads go through a live DashboardTicketBridge with no test seam, so its generation guard has no test.
- Whether a list read can overwrite a flip in the bot editor's lists hasn't been checked.
- The Kanban skill picker says "No skills match." when it withholds another dashboard's skills, the same as a search miss.

**Checked:** 2026-10-24, at #1219 and #1222.

## Reply progress signals

Everything that reacts to a turn's output as it arrives: the agent's text,
and its commentary between tool calls (`message.interim`).

**Siblings:** the compaction spinner's release · the Live Activity's writing
state · a call's background jobs (follow-up, status, session) · Local Live's
writing-again · the writing haptic · Classic speech (phone, CarPlay and calls
from Hermes: commentary is said, see Acknowledging work handed to Hermes)

**Code**
- Events: `Conduit/Services/StreamEventParser.swift`, `Conduit/Services/AppState.swift` (handleStreamEvent, the compaction release)
- Live Activity: `Conduit/Services/LiveTurnActivities.swift`
- Calls: `Conduit/Voice/VoiceBackgroundJobs.swift`, `Conduit/Voice/LocalLive/LocalLiveTurnRunner.swift`
- Haptics: `Conduit/Services/Haptics.swift` (signal)
- Classic: `Conduit/Voice/VoiceTypes.swift` (VoiceAssistantEvent), `Conduit/Services/AppState.swift` (interim/completion voice notifications), `Conduit/Voice/VoiceConversationController.swift` (speech-segment boundaries)

**Rulings**
- Commentary between tool calls is the agent writing, wherever its text is: it releases a compaction claim, shows as writing and moves a call's job along (#912 follow-up, #1191). Classic says it aloud, as Hermes' acknowledgement; nothing else speaks it (Eric 2026-10-27, #1390).

**Open gaps**
- `Haptics.signal` still plays the writing haptic only for `message.delta`.

**Checked:** 2026-10-27, #1390 (Classic speaks commentary, carried from #1384); 2026-10-27, #1374 (the Live Activity's registration only; its writing state is unchanged); 2026-10-24, at #1191.

## Live Activity for a running turn

The Lock Screen and Dynamic Island card for a turn Conduit sent: started when
the prompt is accepted, kept current from the chat's stream while Conduit
runs and by the Conduit plugin through the push relay once it doesn't, and
ended when the turn ends.

**Siblings:** the stream's states (LiveTurnProgress) · the live registry check
when Conduit is back (reconcile) · the card's push token, registered with the
relay · the plugin's reporter (phases, tool categories, context, ends) · the
relay's route, which turns reports into Live Activity pushes · the widget's
Lock Screen and Dynamic Island views · Settings > Notifications > Progress on
the Lock Screen · a tap on the card, which opens the chat · the plugin's
CHANGELOG

**Code**
- App: `Conduit/Services/LiveTurnActivities.swift` (turnStarted, observe, reconcile, register, registerUnregistered), `Conduit/Services/PushNotificationService.swift` (registerLiveActivity), `Conduit/Services/AppState.swift` (the turnStarted call, liveTurnActivitiesRegistrySnapshot)
- LAA Catalyst no-op and check: `Conduit/LAA/Mac/LAAMacUnavailable.swift`, `ConduitTests/LAAMacCatalystTests.swift`
- Widget: `Shared/Widgets/HermesTurnActivity.swift`, `ConduitWidgets/HermesTurnLiveActivity.swift`
- LAA employee mascot on the card (from the chat link's `profile`): `Shared/Widgets/LAAStaffCallActivity.swift` (LAAWidgetStaffArt), `ConduitWidgets/LAA/LAAStaffCallLiveActivity.swift` (LAAWidgetStaffAvatar), `ConduitWidgets/Resources/LAAStaffAvatars.xcassets/`
- Notifier: `notifier/live_activity.py` (the reporter, compacted_from), `notifier/__init__.py` (the hooks that feed it), `notifier/relay/src/live-activities.mjs`, `notifier/relay/src/server.mjs`

**Rulings**
- Live Activities and their Settings control are unavailable in the LAA Mac Catalyst build; the iOS behavior below is unchanged.
- In the LAA build the card shows the employee's bundled mascot instead of the status disc on the Lock Screen and the expanded island, and in the compact and minimal island unless the turn waits on the owner or failed, when the status symbol stays. The profile is read from the chat link the card already opens, so no attribute or relay key changes (HO-15, 2026-11-26, laa/v2-ambient-apple).
- Only a phase, a tool category from a fixed list, a tool count and a context percentage cross the relay; the chat's title stays on the phone (#605, notifier #111).
- A turn's end reaches its card three ways: the stream while Conduit runs, the plugin through the relay, and the live registry once Conduit is back. The relay keeps an end reported before the phone registered the card, and ends a card registered later if it started before that end, never the chat's next turn's (2026-10-27, issue #1361, #1374, notifier #421).
- A turn that a compaction moves to a new session id reports and ends under the id the card was registered with (2026-10-27, #1374, notifier #421).
- The card's registration runs as a background task, so it finishes when Conduit leaves the screen right after sending, and one that didn't reach the relay is sent again when Conduit is next on screen (2026-10-27, #1374).

**Open gaps**
- The relay keeps registrations and unwatched ends in memory: a relay restart during a turn leaves its card to Conduit's next time on screen, or to iOS's 8 hours.
- The live registry check reads the profile and dashboard on screen, so a card from another one ends only by push.
- The registration and its retry go through `URLSession.shared`, so only their decisions (`needsRegistration`, `liveActivityStartedAgo`, `liveActivityRouteExists`) are tested.

**Checked:** 2026-11-26, laa/v2-ambient-apple (LAA mascot on the card; `ConduitTests/LAAAmbientTests.swift` keeps the content-state keys); 2026-10-27, #1374.

## LAA staff on notifications, Live Activities, the Watch and the Mac

Where the LAA build shows which employee is speaking outside a chat: the
notification's mascot, the in-app call card, the Watch's Monet widget and
the Mac's staff panel beside an employee chat (HO-08, HO-15, HO-06, HO-26).

**Siblings:** the notification service extension (Bridge kinds and other pushes) · the turn card (Live Activity for a running turn) · the in-app call screen and its return bar (LAA staff avatars and in-app calls) · the phone-use card (unchanged) · the Watch's Talk complication and control · the Watch context the iPhone shares (Watch padlock in Notifications) · the Work tab's decision badge · the Mac chat section (The open chat in the list beside it) · the Bridge's notification metadata (`bridge/src/notify/index.mjs`, unchanged here)

**Code**
- Notification mascot: `Shared/Notifications/LAANotificationStaffArt.swift`, `ConduitNotificationService/NotificationService.swift` (decorated), `Shared/LAANotificationMeta.swift` (`st`), `scripts/laa/watch-staff-avatars.sh`, `project-laa.yml`
- Call card: `Shared/Widgets/LAAStaffCallActivity.swift`, `ConduitWidgets/LAA/LAAStaffCallLiveActivity.swift`, `ConduitWidgets/LauncherWidgets.swift`, `Conduit/LAA/Ambient/LAAStaffCallActivityController.swift`, `Conduit/LAA/Call/LAACallModel.swift` (the snapshot's didSet), `Conduit/ConduitApp.swift` (the Debug simulator fixture)
- Watch: `Shared/Widgets/LAAWatchAmbient.swift`, `Shared/WatchVoice/WatchCallVoices.swift` (laaAmbient), `Conduit/LAA/Ambient/LAAWatchAmbientSource.swift`, `Conduit/Services/AppState+HermesCalls.swift` (shareWatchCallVoices), `ConduitWatch/WatchLink.swift`, `ConduitWatch/LAA/LAAWatchAmbientRelay.swift`, `ConduitWatch/LAA/LAAWatchMonetIntent.swift`, `ConduitWatch/Widgets/LAAMonetWatchWidget.swift`, `ConduitWatch/Widgets/ConduitWatchWidgets.swift`
- Mac panel: `Conduit/LAA/Ambient/LAAStaffAmbientPanelModel.swift`, `Conduit/LAA/Ambient/LAAStaffAmbientPanel.swift`, `Conduit/LAA/Mac/LAAMacChatsSection.swift`
- Tests: `ConduitTests/LAAAmbientTests.swift`, `ConduitTests/LAAAmbientSnapshotTests.swift`, `ConduitTests/LAAChatVisibilityFilterTests.swift`; captures: `ConduitUITests/LAAAmbientCaptureUITests.swift` (excluded from the integration suite in `scripts/laa/lab/suites.json`), `ConduitWatchUITests/LAAWatchMonetCaptureUITests.swift`, `ConduitWatch/LAA/LAAMonetWatchGallery.swift`, `Conduit/LAA/Ambient/LAAAmbientNotificationFixture.swift` (the banner with its mascot, since `simctl push` does not start the extension)

**Rulings**
- A notification carries one bundled still of the employee it speaks for, copied into the extension at build time and never fetched: `monet.report` and `monet.proactive` always resolve to Monet, `staff.chat` and `staff.message` resolve via `staffHint` (including `laa://chat/<profile>` link fallback in `LAANotificationMeta`) or `profile`, a decision resolves to its asking employee in the sealed `st` or Monet, and any other push is its profile's when that is an LAA employee. An untrusted push, and the timeout fallback, carry none. A Communication Notification avatar is not used: it needs a capability the LAA App ID does not hold (HO-08, C-2.5).
- The extension keeps only the time of Monet's last report in the notification App Group, never its words.
- The call card follows the call screen's state (connecting, listening, thinking, speaking, muted) with the employee's mascot and name and the time since it connected; it ends with the call. Updates are coalesced to one a second. State words are short Japanese (LAACopy), like the phone-use card. Nothing on the Mac (HO-15).
- The Watch's Monet widget shows Monet's mascot and one line: decisions waiting, the time of a report under six hours old, else 話しかける. The values travel in the existing application context and reach the widget as a relevant intent, so the Smart Stack raises it while they matter; there is no App Group on the Watch, so a widget a person placed on a face shows the resting line (HO-06).
- The Mac panel shows only the selected employee's mascot, role, the open chat's model and its last activity; it collapses to one control, and a group room or a non-employee chat has none (HO-26, HO-11). The employee's routines are listed in Alstroemeria › Digital › Routines, not here (one home per feature, 2026-12-10).

**Open gaps**
- The Bridge sends no asking employee on a decision (`st`) and no `ownerRole` on a routine yet, so decisions show Monet and the Mac panel lists only chat-delivered routines (`destination`) until it does.
- The Watch hears of a report only when the iPhone app next runs and shares its context; mirrored notifications themselves are not read on the Watch.
- On the iOS 27 simulator the mascot shows when a notification is held open; the banner and the Lock Screen row show only the app icon (the system's layout, measured with the Debug fixture).
- Real APNs delivery with the attachment, the call card during a real GPT Live call, Smart Stack placement on a real Watch and the Mac panel against the real Bridge are device checks.

**Checked:** 2026-11-29, 1a6345846 (laa/hortensia-chat-filter: `staff.chat`/`staff.message` mascot via `staffHint`/`profile`, `monet.proactive` via `.monet`, `LAAChatVisibilityFilterTests`); 2026-11-26, laa/v2-ambient-apple on a32a3d80: iOS (app, widgets, notification extension, Watch app) and Catalyst Debug builds, the captures above on the iOS 27 and watchOS simulators and the Mac; the unit and snapshot tests in `ConduitTests/LAAAmbientTests.swift`, `ConduitTests/LAAAmbientSnapshotTests.swift` compile but have not yet run in the integration suite (the shared build slot stayed taken).

## Large code blocks in messages

A code block too big to draw at once: its collapsed preview, its line
count and the expanded block.

**Siblings:** the collapsed preview · "Show all N lines" · the expanded
block, drawn in slices · Copy

**Code**
- Slicing: `Conduit/Views/Components/MarkdownLargeDocument.swift` (MarkdownCodeSlicer)
- The block: `Conduit/Views/Components/MarkdownLargeDocumentView.swift` (the code block view, lineStats)
- Tests: `ConduitTests/MarkdownLargeDocumentTests.swift`

**Rulings**
- The slices put back together are exactly the source, so Copy and round trips stay exact.
- A line ends at a `\n` byte, so a block with Windows line endings counts each line once (#894 follow-up, #1191).

**Open gaps**
- `MarkdownCodeSlicer.slice` still splits on a Character `"\n"`, where `"\r\n"` is one Character, so a block with Windows line endings is sliced by its byte budget only.

**Checked:** 2026-11-27, laa/v2-design-textmax (LAA's copy icon keeps a 32 pt minimum and widens with a larger glyph instead of covering the code); 2026-10-24, at #1191.

## Model lists that fail to load

What a model picker shows before Hermes's model catalog has rows: still
loading, a fetch that failed, or a gateway that lists no models.

**Siblings:** the model sheet · the Model page's Default model, Delegate
model and Fallback models editors · a bot's model picker · the voice job and
voice reply model pickers · the Kanban task composer's catalog

**Code**
- The rule: `Conduit/Views/ModelPickerView.swift` (ModelCatalogState, and the model sheet's modelSection, loadModels)
- Model page: `Conduit/Views/AuxiliaryViews.swift` (ModelCatalogPlaceholder, ProfileModelSettingsDetail, DelegationModelSettings, FallbackModelsSettings)
- Bots: `Conduit/Views/BotModelPicker.swift`
- Voice: `Conduit/Views/GeminiLiveViews.swift` (the voice job and voice reply model settings), `Conduit/Services/AppState.swift` (loadVoiceJobModelProviders)
- Kanban: `Conduit/Views/Kanban/KanbanTaskComposerView.swift` (catalogSection)

**Rulings**
- A failed fetch says "Could not load models." with Try Again; "No models are available from this gateway." is only for a catalog that loaded empty; neither shows while loading. A re-load that fails keeps the rows it had (2026-10-24, from #1016's review).
- A list that didn't load is never edited or saved: Save stays off until the catalog is in.

**Open gaps**
- The voice job and voice reply pickers get `[]` for a failed fetch (loadVoiceJobModelProviders), so they can't tell failed from empty.
- The bot model picker says "Could not load models." without Try Again.
- The Kanban composer shows a failed catalog as "No curated model catalog available", whose manual entry still works.

**Checked:** 2026-10-27, at #1395 (search matches show only once the catalog is in; loading, failed and empty states unchanged, the Kanban composer's included); at #1334 (the model sheet's loading, failed and empty states unchanged under its new error row); 2026-10-24, at #1190; a reload that lands under unsaved Fallback models edits keeps them at #1191 (#1016 review).

## The Model sheet's settings

How the composer's Model sheet changes the chat's model, reasoning, speed and
YOLO: each one applies when it's tapped, with no Apply step.

LAA's chat capsules reload `model.options` when the live model/provider changes.
String model lists read the gateway's sibling `capabilities` map; Astra on the
Codex Responses route offers low, medium, high, xhigh and max, matching Hermes'
`CODEX_ASTRA_EFFORTS` and OpenAI's model contract. Picks remain session-scoped.
Regression coverage: `LAAChatRuntimeTests`, `ModelPickerTests` and
`LAAChatRuntimeChipUITests` (Mythos → Astra → Max → Mythos).
Owner acceptance on TestFlight: change Monet's effort after switching models;
the owner's check remains tracked in Linear with the release evidence.

**Siblings:** the sheet's Model rows and search matches (tapped, or picked
with Return), Reasoning pills, Fast mode and YOLO toggles · the composer's
reasoning chip · typed `/model` (opens the sheet),
`/fast` and `/yolo` · a bot's model picker and the Model page's Default,
Delegate and Fallback model editors (not siblings: they're saved with the bot
or the profile, not live session settings)

**Code**
- Sheet: `Conduit/Views/ModelPickerView.swift` (switchModel, runModelPickerSwitch, modelPickerShouldSwitch, applySpeed, applyYolo, applyReasoning)
- Chip and writes: `Conduit/Views/Components/ComposerBar.swift` (the reasoning chip), `Conduit/Services/AppState.swift` (setReasoningEffort, setYoloModeReportingFailure), `Conduit/Services/HermesClient.swift` (setModel, setSpeed, ModelSwitchOutcome)
- Tests: `ConduitTests/ModelPickerTests.swift`

**Rulings**
- Every control applies on tap, like Settings; the sheet has no Apply button and stays open (Eric, 2026-10-27, #1333, #1334).
- A model Hermes wants confirmed asks on the tap; Cancel leaves the checkmark on the model the session still runs. A failed switch puts it back too and says why under the list.
- A switch made mid-turn is held by Hermes for the next turn, and the sheet says it switches when the reply finishes.
- Switching to a model without Ultrafast drops Ultrafast to Fast.
- Errors show in their own section of the sheet, since the composer's banner is behind it.

**Open gaps**
- The checked row doesn't follow a model changed elsewhere while the sheet is open.

**Checked:** 2026-10-27, at #1395 (a search match switches like a tapped row, through the same pick); at #1334.

## Searching for a model

Typing part of a model's name in a model picker to find it, where each match
names the provider that serves it, since several providers often offer the
same model and the pick switches to that provider's route.

**Siblings:** the model sheet (iPhone, iPad and Mac) · a bot's model
picker · the Kanban task's model override · the model sheet's Edit
(visibility) search (not needed: its matches sit under their provider's name)
· the Model page's Default, Delegate and Fallback model editors and the voice
job and voice reply model pickers (not needed: the provider is picked first,
or the menu row already reads "model · provider") · Text (not needed: no
README, docs or Settings caption describes the pickers)

**Code**
- Matching and the result row: `Conduit/Views/ModelSearch.swift` (ModelSearchQuery, modelSearchMatches, modelSearchHighlight, modelSearchFocusesOnOpen, ModelSearchResultText)
- Model sheet: `Conduit/Views/ModelPickerView.swift` (searchField, searchResultsSection, pickHighlightedMatch, modelRow's showsProvider)
- Bots: `Conduit/Views/BotModelPicker.swift` (searchResults)
- Kanban: `Conduit/Views/Kanban/KanbanTaskComposerView.swift` (KanbanModelOverrideSheet's searchMatches)
- Tests: `ConduitTests/ModelPickerTests.swift`

**Rulings**
- Every match shows its provider under the model; the same model from two providers is two matches (Eric, 2026-10-27, #1388).
- Every word typed must appear in the model's id or label or the provider's names, so "sonnet openrouter" finds one provider's Sonnet.
- The model sheet's search hides models and providers hidden with Edit; Edit's own search still finds them.
- On a Mac or with a hardware keyboard the sheet opens with the search focused, ↑ and ↓ move a highlight, Return picks the highlighted match as a tap would (the sheet stays open, per "The Model sheet's settings") and Esc closes the sheet. On touch the keyboard stays down until the field is tapped, and Return only puts it away.

**Open gaps**
- A hardware keyboard connected while the sheet is open doesn't turn on the highlight until the sheet opens again.

**Checked:** 2026-10-27, at #1395.

## Files over the size limit

What Conduit says when a file is too large to attach, and which limit it
names.

**Siblings:** the chat composer (picker, drop, camera) · pasting into the
composer · the share extension · Ask Hermes About Screen · a recorded voice
message · the group room composer · the Settings caption for the limit

**Code**
- The limit and its message: `Conduit/Views/Components/ComposerAttachments.swift` (AttachmentSizeLimit, tooLargeMessage)
- Chat composer: `Conduit/Views/Components/ComposerBar.swift`
- Paste: `Conduit/Views/Components/ComposerPasteTextView.swift`
- Dropped files: `Conduit/Views/Components/AttachmentDrop.swift` (through AttachmentStaging.stageCopy, the Document picker's path)
- Share extension: `Conduit/Services/AppState+ShareDraft.swift`
- Ask Hermes About Screen: `Conduit/Intents/AskHermesAboutScreenIntent.swift`
- Voice message: `Conduit/Services/AppState+VoiceMessage.swift`
- Group rooms: `Conduit/Services/GroupRoomFiles.swift` (stagingLimit, tooLargeMessage), `Conduit/Views/Components/GroupRoomComposer.swift`
- Settings: `Conduit/Views/AuxiliaryViews.swift` (the attachment size limit setting)

**Rulings**
- The message names the limit that refused the file. When that is the user's Settings limit it says where to raise it; when it is a route's own cap at or below the Settings limit (a group room takes 50 MB), it names that cap and offers no setting (2026-10-24, from #935's review, #1190).

**Open gaps**
- The voice message says "larger than your attachment size limit" without the size or where to change it.
- A pasted picture link whose header claims more pixels than a reply's picture may have is refused as "The image provider returned invalid image data.", not as too large.
- The Settings caption doesn't say that a group room takes at most 50 MB whatever the limit.

**Checked:** 2026-10-28, #1411 (dropped files refused with the same limit and message as picked ones); 2026-10-24, at #1190; the paste's pixel bound at #1191 (#892 review).

## Sending files in a chat

How a message's pictures and files go up to Hermes before the prompt, and
how long a large one may take on a slow link.

**Siblings:** the chat composer (picker, drop, camera, paste) · the share
extension · Ask Hermes About Screen · a recorded voice message · Bot Chat and
project chats (the same send) · the group room composer (its own upload) ·
the socket's keepalive, the network path change's probe and the foreground
connection check · Settings captions, briefings, the notifier's tool text and
README (none describes upload size or timing) · the notifier (the upload is
Hermes' own RPC)

**Code**
- The send: `Conduit/Services/AppState.swift` (sendMessage: image.attach_bytes, file.attach when Hermes refuses the image, file.attach for every other file)
- Resizing a picture: `Conduit/Services/PictureUpload.swift`, `Conduit/Services/AppState.swift` (AttachmentHelper.pictureForHermes)
- Budgets and the socket: `Conduit/Services/HermesClient.swift` (uploadTimeout, attachImage, attachFile, requestsBeingWritten, keepaliveQuietTimeLeft, probe, healthCheck)
- Group rooms: `Conduit/Services/GroupRoomFiles.swift` (timeoutMilliseconds)
- Tests: `ConduitTests/HermesClientTests.swift`, `ConduitTests/ComposerAttachmentPolicyTests.swift`

**Rulings**
- A picture sent as an image whose long edge is over 2048 px goes as a 2048 px JPEG (quality 0.85), upright, with a .jpg name, or a 2048 px PNG when some of its pixels are see-through (an alpha channel alone still goes as a JPEG); one that size or smaller, an animated one, or one the JPEG wouldn't make smaller goes as it is. The chat shows the picture as picked. Files sent as files are never changed (Eric, 2026-10-25, #1268, for #1265: a full-size photo on a slow link outlasted Hermes' own socket ping and dropped the connection).
- An upload's budget is two minutes, or about 1 s for every 64 KB it carries (about 0.5 Mbit/s) if that is longer, for a picture and a file alike; a group room's upload allows the same rate, with its own three-minute floor (2026-10-25, #1265 report: 3 to 4 MB photos failed now and then under the 30 s every request had).
- While a frame of 256 KB or more is still being written (a cancelled request's too), the keepalive, the network path change's probe and the foreground check don't ping: a ping queued behind it can't be answered in time and would drop a working socket. The request's own budget answers for the socket, and once it ends the pings come back; a cancelled request's frame counts until the socket finishes or fails the write, two minutes at most (2026-10-25, #1265 report).

**Open gaps**
- Files go up one after another as base64 over the chat socket; nothing shows how far an upload has got.
- The foreground check skipped behind an upload counts as passed, so a chat resumed then finds a dead socket only when that upload's budget ends or its write fails.

**Checked:** 2026-10-25, at #1268.

## Phone change errors

What Hermes and the user are told when a calendar, reminder or alarm change
can't be made on the phone.

**Siblings:** a change from a voice call (PhoneVoiceTools) · a change queued
by Hermes through the notifier (its result note) · the phone sync status line
· alarms and timers · the wording the notifier's tools give models · Pulse
(the `pulse_turn` refusal, and a suggestion's Add or Undo the phone store
refuses)

**Code**
- Calendar and reminder errors: `Conduit/Phone/EventKitPhoneSource.swift` (PhoneCalendarSourceError, apply, moveDestination)
- Alarm errors: `Conduit/Phone/PhoneAlarmSource.swift` (PhoneAlarmError)
- Voice tools: `Conduit/Phone/PhoneVoiceTools.swift` (the add, change, delete and alarm tools' catches)
- Queued changes and status: `Conduit/Phone/PhoneSyncEngine.swift` (record, lastError, describe)
- Notifier: `notifier/phone_tool.py` (the wording models read, `pulse_turn` among it), `notifier/pulse_proposals.py` (a suggestion's refusals)
- Pulse, on the `pulse` branch only: Conduit/Services/PulseSettings.swift (PulseRefusal: what a suggestion's refusals say)

**Rulings**
- An error names what is missing: the item ("That item isn't on this iPhone any more."), or the calendar or list it was to move to, which leaves the item in place (2026-10-24, from #876's review, #1190).
- Voice tools turn only a missing item on a change or delete into "read the calendar again for its id"; every other error reaches the model as "It couldn't be changed: <reason>" (or added, deleted, set, cancelled) with the error's own text (2026-10-24, #1190).
- While a Pulse turn is in flight in Pulse's chat, `conduit_calendar` and `conduit_phone` refuse a change asked for from that chat, or from a call Hermes names no chat for, with `pulse_turn`: Pulse is taking a turn there and nothing in it can change the phone, so ask again once its message is in. A suggestion's Add or Undo that the phone store refuses shows the store's own note on the Pulse screen and leaves the suggestion to tap again; Undo before the phone has sent what it added says to try again in a moment (2026-10-27, notifier #417, #1356).

**Open gaps**
- Adding an event or reminder when the phone has no default calendar or list (and the one named is gone) says "That item isn't on this iPhone any more."

**Checked:** 2026-10-27, at #1375, carrying #1356 from the `pulse` branch (Pulse's `pulse_turn` refusal and a suggestion's refusals, with notifier #417); 2026-10-24, at #1190.

## Live-call sends on a slow connection

How a live call's microphone audio, and the text turns and tool answers
sent beside it, go out when the connection stops taking them: in order,
with a bounded backlog, so a stalled socket doesn't pile up audio the model
can't use or hold text without end.

**Siblings:** Gemini Live · Qwen Live (its socket goes through the same writer) · Grok Live · Local Live · GPT-Live (WebRTC) ·
Classic's transcription streams · Watch calls (Gemini, Qwen, Grok, Local Live; GPT-Live over the host's audio bridge)

**Code**
- The writer: `Shared/GeminiLive/LiveVoiceSocketWriter.swift` (maxQueuedAudio, maxQueuedOther, Backlogged); what counts as audio: `Shared/GeminiLive/GeminiLiveProtocol.swift` (LiveVoiceClientMessage.isAudio)
- Sessions: `Shared/GeminiLive/GeminiLiveSession.swift`, `Shared/GrokLive/GrokLiveSession.swift`, `Shared/LocalLive/LocalLiveSession.swift`
- Watch: `ConduitWatch/WatchDirectCallModel.swift` (maxSendsInFlight, flushUplink; the same Gemini, Grok and Local Live sessions), `ConduitWatch/WatchBridgeCallModel.swift` (sendsInFlightLimit, eventsInFlightLimit, GPT-Live's bridge socket)
- Classic: `Conduit/Voice/SpeechServerTranscription.swift`, `Conduit/Voice/HermesLiveTranscription.swift` (sendChain)

**Rulings**
- Each connection's frames go out one at a time, in order. Up to 96 capture chunks of audio may be outstanding, the one on the socket included: for Gemini about two seconds of the tap's 1,024-frame buffers at 48 kHz (longer on a route that captures at a lower rate), and the same count of Grok's and Local Live's own chunks; audio past that is dropped as it arrives. Frames for a socket the session replaced fail instead of going out, and dropped audio is logged (2026-10-24, #1223).
- Text turns, context notes and tool answers are never dropped on their own. Up to 32 may be outstanding, the one on the socket included; one more means the socket stopped taking frames, so everything it holds fails and the session reconnects, each frame's failure handler handing its result back as for any failed send (2026-10-25, #1231).
- GPT-Live's audio on the phone is WebRTC's to pace; on the Watch it goes over the host's audio bridge, already capped at 20 sends in flight. The bridge's text events (Hermes' replies) are capped too: before each reply goes out, 32 events outstanding on the connection means the socket stopped taking them, so the Watch rejoins and the replies not yet sent stay pending for the new connection. A reply's chunks go out together, so one reply can take the count past 32. The check guards growth: a stalled socket with nothing more to send holds what it has, and the bridge's ping watchdog ends it (2026-10-25, #1231). Classic's transcription streams keep a whole utterance, since dropping audio there loses words (2026-10-24, #1223).

**Open gaps**
- On the Watch's GPT-Live bridge, a reply already handed to a socket that then drops is lost with it, on any dropped connection and not only a backlogged one: the bridge sends without asking for a confirmation, where the phone's writer hands a failed frame's result back.

**Checked:** 2026-10-25, Qwen in the siblings, at #1182, carried in #1235; #1231, for the text cap; 2026-10-24, #1223.

## Speech stream failures

What a spoken reply says when its speech stream fails partway: Classic voice
and Read Aloud speak through Hermes's speech stream or the user's speech
server.

**Siblings:** the Hermes speech stream · the speech-server speech stream ·
the one-shot fallback a Hermes stream falls back to before any audio · the
speech-server transcription stream (listening, not speaking)

**Code**
- Hermes speech: `Conduit/Voice/HermesVoiceGateway.swift` (HermesSpeechStream: pathLostError, armFinishIdleTimeout, socketWentSilent, the fallback)
- Speech server: `Conduit/Voice/SpeechServerSpeech.swift` (SpeechServerSpeechStream)
- Listening: `Conduit/Voice/SpeechServerTranscription.swift`
- Keepalive: `Conduit/Voice/VoiceSocketKeepalive.swift`

**Rulings**
- A dead Hermes speech stream is reported as a lost connection, not a timeout: "Lost the connection to Hermes speech." "Timed out" is only for a live stream that went quiet after some audio (2026-10-24, from #980's review, #1190). The speech-server speech stream can't tell yet (Open gaps); listening on a speech server says "Lost the connection to your speech server." when a send fails or the server closes early.
- Before any audio, a Hermes stream that drops or goes quiet tries the one-shot fallback instead of failing.

**Open gaps**
- The speech-server speech stream has no keepalive, so a dead path there shows as "Your speech server stopped speaking." after its idle timeout.

**Checked:** 2026-10-24, at #1208, carried in #1229.

## Profile config saves

Every change Conduit makes to a profile's Hermes config. Most are a GET, a
change and a PUT of the whole document, so two that overlap read the same
old config and the later one puts back what the earlier one changed.

**Siblings:** voice settings (providers, typed fields, live transcription) ·
the speech server page · Local Live settings · the toolset provider endpoint
(Hermes writes the config) · the Model page's savers and fallback models ·
the main and voice reply models (`/api/model/set`, Hermes writes the
config) · Advanced settings (`setProfileSetting`, and the default profile's
context engine and memory provider through `/api/dashboard/plugin-providers`)
· display preferences · Capabilities' skill and toolset switches, backends,
terminal backend, connectors and installs (Hermes writes the config; see
Skill and tool switches) · the bot editor's skills, tools, MCP servers and
model (`profiles.configure`, `mcp.servers.add`) · the busy input mode
(`config.set busy`) · the Conduit plugin's install and update (Hermes writes
the plugin list)

**Code**
- Queue: `Conduit/Services/ProfileConfigWriteQueue.swift`
- Voice: `Conduit/Voice/HermesVoiceConfigurationService.swift` (save, saveLiveTranscription, saveVendorSelection, saveProviderSelection), used by `Conduit/Views/VoiceSettingsView.swift`, `Conduit/Views/SpeechServerSettingsView.swift`, `Conduit/Views/LocalLiveViews.swift`
- AppState: `Conduit/Services/AppState.swift` (updateProfileConfig, setDisplayPreference, setProfileFallbackModels, setProfileMainModel, setVoiceReplyModel, setProfileSetting, toggleSkill, toggleToolset)
- Capabilities: `Conduit/Services/CapabilitiesStore.swift` (request, writesProfileConfig)
- Gateway RPCs: `Conduit/Services/HermesClient.swift` (configureBotProfile, configureBotModel, addBotMcpServer, setBusyInputMode)
- Plugin update: `Conduit/Services/NotifierPluginUpdate.swift` (NotifierPluginUpdater install and update requests)
- Tests: `ConduitTests/HermesVoiceConfigurationServiceTests+OverlappingSaves.swift`

**Rulings**
- Every profile config write, whichever page or service makes it, runs in the one app-wide queue, one at a time; a failed one doesn't hold up the next (2026-10-24, #1222, from #1004).
- Credentials go to `/api/env` and the speech server's voice key to the notifier's token store, and connector tests and sign-ins change no config, so none of them waits in the queue. Session-scoped
`config.set` (model, reasoning, speed, yolo for one chat) changes no config
file either. `profiles.create` (New Bot, Duplicate) writes a new profile's
first config, which nothing else is saving yet, and Delete Bot
(`DELETE /api/profiles/{name}`) removes the whole profile, so neither waits. The notifier, the Watch and
CarPlay don't write a profile's config, and the host-run plugin update
(`/self/update`) runs as a job on the host that changes the plugin's files,
not the config.

**Open gaps**
- A config edit from Hermes Desktop or the terminal can still land between Conduit's GET and PUT; Hermes has no revision check to refuse the stale PUT.

**Checked:** 2026-10-26, #1282 (the Thinking choice writes `display.show_reasoning` and `display.conduit_thinking_on_request` in one save); 2026-10-25, at #1230 (host-run plugin update recorded); at #1222.

## Wake phrase

Saying a phrase while Conduit is open starts voice on that phrase's profile.

**Siblings:** the foreground listener (iPhone and CarPlay) · Settings' Wake
phrase section and its captions · LAA's passive text-reply audio policy · Siri, Shortcuts and the Action button (the
other ways to start, in Starting a call) · the Sherpa wake service (not
wired into the app, so not needed)

**Code**
- Listener: `Conduit/Voice/Wake/AppleSpeechWakeWordService.swift` (makeRecognizers, watchInterruption), `Conduit/Voice/Wake/WakeSpeechLocale.swift`, `Conduit/Voice/Wake/WakePhraseMatcher.swift`
- When it listens: `Conduit/Services/AppState+WakePhrase.swift`, `Conduit/Voice/Wake/WakeLifecycleCoordinator.swift`
- Settings: `Conduit/Views/VoiceSettingsView.swift` (the Wake phrase section), `Conduit/Views/AuxiliaryViews.swift` (wakeSettings), `Conduit/Services/AppState+WakePhrase.swift` (wakeListenedPhrases)
- LAA audio policy and diagnostics: `Conduit/Voice/VoiceAudioSessionCoordinator.swift`, `Conduit/Views/Components/MarkupBlock.swift`, `Conduit/Services/LAALaunchAudioDiagnostic.swift`, `Conduit/Services/MetricKitReports.swift`
- Tests: `ConduitTests/WakePhraseCompilerTests.swift`, `ConduitTests/SpeechRecognitionLocaleTests+WakePhrases.swift`, `ConduitTests/WakeLifecycleTests.swift`, `ConduitTests/LAAChatDesignTests.swift` (music ownership)

**Rulings**
- Recognition is on-device only, and nothing is recorded or kept (#174).
- In LAA Mac Catalyst, the CarPlay wake switch is hidden; CarPlay is not included (BUS-322).
- In LAA (HO-27), foreground wake pauses while another app is playing audio, regardless of the legacy listen-over-audio setting. Observation stays available to resume wake when the other audio ends; it does not acquire the record route. Passive text-reply playback does not acquire an audio lease while other audio is playing; explicit voice actions remain separate. The upstream setting still governs listening over other audio.
- A Latin-letter phrase is heard in the app's locale. A phrase in another writing system is heard by a recognizer for a language that writes it, the person's own first (the app's language only when it has an on-device model), up to three languages at once; Settings names the language, or says this iPhone can't hear the phrase (2026-10-24, #1222, from #1004).
- Phrases in Han, kana, Hangul and Thai match as a run of characters, two at least, since those recognizers don't space words; the matcher reads scripts through WakeSpeechLocale, so the two agree (2026-10-25, #1230).
- A phrase past the third language isn't heard, and Settings says so beside it. The cap counts every profile's phrases on the dashboard, in the listener's order, so Settings and the listener agree (2026-10-24, #1222 review).
- After an interruption with no end from iOS, listening resumes only when no phone call is in progress, no other Conduit audio owner has the session and the session activates again (2026-10-24, #1222, from #1004).

**Open gaps**
- A phrase spelled in Bopomofo or in loose Hangul jamo goes to the right language but can't match: the recognizer writes Han characters and whole Hangul syllables (#1230 review).
- Han-only phrases on a phone with no Chinese or Japanese language set are heard in Simplified Chinese; a Japanese kanji-only name may be missed.

**Checked:** 2026-12-06, d1842ee46 (laa/env-opt-wp4: moved music ownership test from deleted LAAChatProjectTests into `ConduitTests/LAAChatDesignTests.swift`); 2026-11-25, laa/v2-chat (music-safe passive wake and text-reply audio, LAA and upstream wake lifecycle assertions checked in source); 2026-10-25, the Qwen call screen holds the listener, at #1182, carried in #1235; at #1230 (halfwidth Hangul, Jamo extensions, Bopomofo); at #1222.

## Dictation and voice message length

How long the microphone stays open for words that become text, and how much
audio is kept for them.

**Siblings:** composer dictation (chats, project chats, Bot Chat, group
rooms; Apple, Apple's new model and Hermes engines) · voice messages ·
Classic voice utterances

**Code**
- Dictation: `Conduit/Voice/ComposerDictationService.swift` (maximumDuration), `Conduit/Voice/DictationRecognizers.swift` (HermesDictationRecognizer.maximumRecordedBytes)
- Voice messages: `Conduit/Voice/VoiceMessageRecorder.swift` (maximumDuration)
- Classic: `Conduit/Voice/VoiceConversationController.swift` (maximumUtterance)

**Rulings**
- Dictation and voice messages stop by themselves at 15 minutes and keep what was said; Hermes dictation keeps at most that much audio for its upload (2026-10-24, #1222, from #1004).
- A Classic utterance ends at 60 seconds.

**Open gaps**
- Dictation stopping at the limit says nothing; the words are in the draft.

**Checked:** 2026-10-24, at #1222.

## Send while dictating

What the composer offers while a dictation runs: a wide Stop in Send's
place until the words are in the draft, so they're read over before they
go. Talking and sending in one go is Voice message's or Voice's job.

**Siblings:** chat composer (chats, project chats, Bot Chat; done) · group
rooms (done) · the full editor, both composers' (done, it shows the same
Stop) · the hardware Return key with Return sends on (done, it stops the
dictation, in chats, group rooms and the full editor, #1394) · the big voice button set to Dictation (done, its second
tap does what the Stop does, a settle included) · Voice
message's hold to record, let go to send (not changed, it's the one-tap
path) · docs/VOICE_SETTINGS.md "Dictate into the composer" (done) · strings (not
needed, Stop, Cancel, Transcribing and the dictation labels are already
translated) · Watch and CarPlay (not needed, no composer dictation) · the
notifier (not needed, dictation is app-side)

**Code**
- Policy: `Conduit/Voice/ComposerDictationService.swift` (ComposerDictation.holdsSendSlot, slotFace, slotTap; the service's settleGrace, settleCanEnd, slotFace and tapSlot; reserveStart and startToken, which let Cancel call off a start; receive clears isTranscribing once words land)
- The Stop: `Conduit/Views/Components/ComposerDictationStopButton.swift`
- Chat composer: `Conduit/Views/Components/ComposerBar.swift` (trailingControl, dictationHoldsSendSlot, submitFromReturnKey, applyDictationRequest for the big voice button, the full editor's buttons)
- Group rooms: `Conduit/Views/Components/GroupRoomComposer.swift` (sendSlot, dictationHoldsSendSlot, isDictationActive, submitFromReturnKey)
- Tests: `ConduitTests/DictationEngineTests.swift`, `ConduitTests/AppStateVoiceCapabilityTests.swift`

**Rulings**
- Send isn't offered while dictating, from the tap that starts it until its last words are in (a Hermes upload included). A wide Stop holds its place and the small mic steps aside; Send comes back with the words in the draft. Send doesn't stop and send in one tap (Eric, 2026-10-26, #1309, #1315).
- The Stop takes the whole slot, so a running reply's Stop, Steer or Queue comes back after the dictation too (2026-10-26, #1315).
- The LAA build has no mic in a chat's or a group room's composer or their full editors (owner, 2026-11-09), so there no dictation takes Send's place; the upstream build keeps both.
- Once stopped, the Stop shows Transcribing (an Apple engine finalizing, or Hermes) and waits out a 3.5 second grace, so a tap can't cut off its final words. That outlasts either Apple engine's whole settle, so only Hermes ever offers Done: past the grace it reads Done and ends the dictation there, keeping the draft's words, so a slow host never holds Send back. A Hermes dictation none of whose words are in yet waits throughout; once its first words land it settles like any engine's, and typing ends it (2026-10-26, #1315 review).

**Open gaps**
- A Hermes upload none of whose words reached the draft can't be cut short: Transcribing waits until the words come or the watchdog ends it with its message. A dropped connection now adds up to about two minutes of retries to that wait, longer when each attempt runs to its timeout, up to the watchdog; Cancel ends it and keeps the recording for Retry (2026-10-27, #1380).
- Not yet checked on a device: the Stop's width and the swap in the controls row and the full editor, with long translations and large text.

**Checked:** 2026-11-09, laa/group-composer (LAA: no composer mic in chats or group rooms); 2026-10-27, at #1385.

## Hermes dictation kept until transcribed

A Hermes dictation's recording is written to the iPhone before it is
uploaded and kept until its words are in a draft. Once it is saved
(when the dictation stops), a dropped connection, a failed upload or
Conduit stopping doesn't lose what was said.

**Siblings:** chat composer (chats, project chats, Bot Chat, the full
editor; done, Retry and Delete above the composer) · the big voice button
set to Dictation (done, same service) · group rooms (done, Retry and
Delete above the room's composer, the words into the room's draft) ·
voice messages (not needed, the audio file is the message and goes with
it) · Classic utterances (not needed, not dictation) · Apple and Apple's
new model (not needed, on the iPhone) · docs/VOICE_SETTINGS.md "Dictate
into the composer" (done) · Watch and CarPlay (not needed, no composer
dictation)

**Code**
- Store and retry policy: `Conduit/Voice/DictationClipStore.swift` (DictationClipStore, DictationUploadRetry)
- What the composer offers: `Conduit/Voice/DictationClipInbox.swift` (keep, release, delivered, retry; AppState.restoreRetriedDictation)
- The recognizer: `Conduit/Voice/DictationRecognizers.swift` (HermesDictationRecognizer keepRecording, upload, cancel, deliver)
- Wiring: `Conduit/Voice/ComposerDictationService.swift` (clipInbox, makeRecognizer clips), `Conduit/ConduitApp.swift` (load at launch), `Conduit/Services/AppState+PendingSend.swift` (ComposerRestoreRequest.dictationClipID)
- The row: `Conduit/Views/Components/UndeliveredDictationNotice.swift`, `Conduit/Views/Components/ComposerBar.swift` (retryDictationClip; AppState.durableComposerDraftKeyOnScreen), `Conduit/Views/Components/GroupRoomComposer.swift` (retryDictationClip; AppState.appendToRoomDraft)
- Tests: `ConduitTests/DictationClipStoreTests.swift`, `ConduitTests/DictationClipInboxTests.swift`

**Rulings**
- The recording is on disk (Application Support, out of backups) before the upload starts, and goes once its words reach the draft; a long recording Hermes answers empty for is kept too (2026-10-27, #1380).
- An upload that fails on the connection or a busy host is tried again after 5, 15, 30 and 60 seconds while the Stop reads Transcribing (a dropped connection, a timeout, 408, 429 or a 5xx other than 501); a sign-in, any other 4xx or Hermes' own error isn't (2026-10-27, #1380). The settle watchdog (the longest single upload plus 10 seconds) isn't stretched to cover every retry: it still bounds how long Send waits, and a dictation it ends keeps its recording for Retry (2026-10-27, #1385).
- A recording whose words never came is offered above the chat composer and the group room composer for its own host and profile, with Retry (one upload; the words go into the draft that was on screen) and Delete (asks first). One kept from a dictation still listening when it ended counts when 2 seconds or longer (2026-10-27, #1380).
- A Retry that Hermes answers empty for deletes a recording under 10 seconds and keeps a longer one, as the first upload does. A Retry whose recording is gone drops the row quietly; one whose recording can't be read keeps the row and says so (2026-10-27, #1385).
- A Retry's words go to the draft on screen when it was tapped, even if another chat or room opened meanwhile. A chat's is named by its durable id, so a chat whose runtime id is reused elsewhere never gets them, and a chat deleted by then hands them to the draft on screen, as a failed send does; a room's by the dashboard and room, and a room gone by then (or on a dashboard switched away from) takes nothing and the recording stays. A chat's words still waiting for its composer when the dashboard is left go with it, and the recording is offered again. A disbanded room, or a host without room sends, offers none; a room send in flight doesn't hide the row, since the draft still takes words (2026-10-27, #1385).
- Kept recordings go once two weeks old, and past twenty the oldest go, the next time Conduit opens or a recording is delivered or deleted (2026-10-27, #1380).

**Open gaps**
- A recording is written when the dictation stops, not while it runs: Conduit ending mid-dictation still loses it.
- Recordings over about 9 minutes exceed the host's 25 MB transcription limit once base64-encoded, so their upload and Retry fail the same way.

**Checked:** 2026-10-27, at #1385.

## Chats top bar and search

The Chats screen's controls: the profile row, the filter, Projects,
Artifacts, New chat and the search field, and how they lay out when the
profiles don't fit beside the controls.

**Siblings:** the chats list · the Projects view (same bar and field) · the
one-row bar (every profile fits) and the stacked bar (profiles on their own
row) · iPad and Mac (same view) · searching messages ("In messages")

**Code**
- Bar layout: `Conduit/Views/V2/V2TopBar.swift` (ViewThatFits: one row, else stacked with lowerLeading under the profiles)
- Controls and search: `Conduit/Views/V2/V2ChatsView.swift` (trailingControls, stackedLeading, barUnstacked, setBarStacked, filterPill, barSearchField, searchField, searchCapsule)
- Message match row ("In messages"): `Conduit/Views/V2/V2SessionRow.swift` (V2ContentMatchRow: two lines of matching text, four at accessibility text sizes)

**Rulings**
- The profiles get their own row when they don't fit beside the controls, and the filter becomes a labeled pill under them (2026-10-22, #1117, Eric).
- In the stacked bar, search is a magnifier leading the controls. Tapping it turns the whole second row (filter and controls) into the field with Cancel until the search is cancelled, the list has no search row, and the filter pill fills the row up to the controls. The one-row bar keeps the field as the list's first row (2026-10-24, #1199, Eric).
- Going from the stacked bar to the one-row bar carries a query over to the list's field and closes an empty open field (2026-10-24, #1199).
- The list's search row follows the bar's layout, starting from the last layout seen (`barStackedKey`). Before any layout is known (first launch) the row stays out until the one-row bar appears; a change of layout (rotation, a profile added) animates it in or out (2026-10-24, #1206: implementation of #1199's open gap).

**Open gaps**
- A launch whose layout differs from the last one seen still starts from the old layout, so the row can show for a frame or arrive a frame late: the iPad was rotated or profiles were added while Conduit was closed, or another iPad window in the other layout wrote the shared key last. Closing it needs the bar's choice before the first frame, which `ViewThatFits` doesn't expose.

**Checked:** 2026-10-26, #1328 (the chip names Home apart from hidden projects); #1322 (the chip and filter pill also name hidden projects, "Project chats in Chats"); at #1319 (trailingControls' swapped voice steps aside beside a chat, see Voice beside the tabs); the match row at #1208, carried in #1229.

## Project chats in Chats

Which of a project's chats the Chats list shows: Settings > Appearance >
Project chats (Off, Recent, All) and Filter ▸ Projects, which leaves the
projects you untick out.

**Siblings:** the Chats list with no filter · the status, Starred and source
filters (they look through project chats too) · search and "In messages" ·
the project's own page · pinned chats · All profiles · the iPad and Mac list
(same view) · the empty list · Sync across devices · the Settings caption ·
the chat pickers that read the same catalog (CarPlay's chat list, the Home
Screen widget's and the Share extension's pickers, the home voice button's
Recent menu) · the Archived sheet · README.md

**Code**
- Setting, its default and hidden projects: `Conduit/Models/ChatListSections.swift` (ProjectChatsInChats, deviceDefaultKey, settleDefault, HiddenChatProjects)
- Old installs keep Off: `Conduit/Services/AppState.swift` (init, after the dashboard registry loads)
- List and menu: `Conduit/Views/V2/V2ChatsView.swift` (mainListShows, uncachedFilterRows, projectsFilterMenu, projectToggle, hiddenProjectCount, shownHiddenProjectCount, hidesEverything, selectionTitles, searchCapsule)
- Project of a row: `Conduit/Services/AppState.swift` (knownProjectID: the chats the project tree previews)
- When the tree loads: `Conduit/Services/AppState.swift` (catalogLoadsRefreshProjectTree, loadProjects, refreshProjects)
- Settings: `Conduit/Views/AuxiliaryViews.swift` (Project chats section)
- Sync: `Conduit/Services/AppState+SyncedPreferences.swift` (app.project_chats, hiddenChatProjectsSlot as app.hidden_chat_projects)

**Rulings**
- Recent is the default for a new install; a phone signed in before the change keeps Off, set once at launch from its saved dashboards or connection (a launch that can't read the dashboard registry, on a locked phone, leaves it to a later one), and a choice already made stays (2026-10-26, #1317, Eric). That default is the device's own (`deviceDefaultKey`), never the synced choice, so it can't overwrite a choice made on another device; a synced choice wins over it.
- Filter ▸ Projects is a multi-select with every project ticked to start, Home's chats standing in for the ones in no project ("Not in a project" without a Home). It narrows every filter, is kept per profile, and All doesn't clear it; the gold chip names it and its × shows every project again (2026-10-26, #1317, Eric picked a menu over a switch on each project). The chip counts projects ("2 projects hidden") and names Home on its own ("Home hidden", or "Chats outside projects hidden" without a Home), since Home's chats are in no project (Eric, 2026-10-26, #1328).
- A pinned chat stays listed whatever is hidden, and a search looks through every chat, a hidden project's too, as it does with the setting at Off (#708).
- A hidden project's chat that waits for approval leaves the list like its other chats, but the filter's amber dot and its spoken count still count it, and Needs approval lists it (its count too), so hiding a project never keeps a wait from the dot out of Needs approval (2026-10-26, #1322; Needs approval in #1328, Eric). Starred and the sources still narrow Needs approval as they narrow every filter, while the dot counts every wait; that predates hidden projects.
- When hidden projects are what empty the list, under any filter, the empty list says so and points to Filter > Projects instead of the filter's own wording (2026-10-26, #1322).
- Filter ▸ Projects is offered once the profile has a project besides Home; with Home alone it would only hide every chat. On the Projects page, which lists every project, the bar's chip and filled icon leave hidden projects out (2026-10-26, #1322).
- Filter ▸ Projects isn't offered in All profiles, where projects belong to one profile; the Settings switch still applies there to the projects of the profile in use, as before (2026-10-26, #1322).
- The LAA build has no Hermes project pages (its projects are Work's, on the Bridge), so a session-catalog read there no longer re-reads the project tree: the Mac's five-second chat-list poll sent `projects.tree` and republished the unused project state each time. Explicit reads (`refreshProjects()`, after a project is created, renamed, deleted or a chat moved) still load it (2026-12-07, laa/mac-skip-project-tree-poll-20261207).
- The chat pickers (CarPlay's chat list, the widget's and Share extension's pickers, the home voice button's Recent menu) and the Archived sheet follow neither: each picks a chat to talk to or restore from every chat, and never hid project chats (2026-10-26, #1322).

**Open gaps**
- Until the profile's projects load, nothing is hidden: every chat would read as one in no project.
- A row's project comes from the chats the project tree previews, so a project chat beyond its preview counts as in no project: it shows with the setting at Off, and hides with "Not in a project".

**Checked:** 2026-12-07, laa/mac-skip-project-tree-poll-20261207 (LAA build: no `projects.tree` per catalog read; `ConduitTests/AppStateMoveSessionTests.swift` (testCatalogReadSkipsTheProjectTreeInTheLAABuild), the move tests' explicit reads unchanged; `laa-app-gate pre hortensia`); 2026-10-26, #1328.

## Pinned chats order

The Pinned section in the order the person sets (issue 1354): a pinned chat
dragged in place in the Chats list, or moved in Reorder pinned chats.

**Siblings:** the Chats list's Pinned section · the Projects view's Pinned
section · All profiles (a section per profile, and the mixed Pinned section)
· the iPad and Mac list (same view) · the classic drawer · Reorder pinned
chats (from a pinned row's touch-and-hold menu and the Pinned header's) · the
row's swipes and touch-and-hold menu, which a drag must not take over ·
VoiceOver · pin sync with Hermes (#555) · Sync across devices and its
Settings caption · CarPlay's chat list · the chat pickers (the Home Screen
widget's and the Share extension's) · README.md

**Code**
- Order: `Conduit/Models/PinnedChatOrder.swift` (arrange, orders, movableOffsets), `Conduit/Services/AppState+PinnedChatOrder.swift` (arrangePinned, movePinnedChats, pinnedChatsForOrdering, pinnedChatOrderSlot), `Conduit/Services/AppState.swift` (pinnedChatOrder, setPinnedChatOrder, dropFromPinnedChatOrder from storePins and removePinnedState)
- Chats list: `Conduit/Views/V2/V2ChatsView.swift` (nestedSections, listRows' movesPinned, dragsPinned, pinnedHeader, projectsList, V2SessionActions' onReorderPinned)
- Sheet and menu: `Conduit/Views/PinnedChatsOrderSheet.swift` (reorderPinnedChatsMenu for the Pinned headers), `Conduit/Views/SidebarView.swift` (SessionActionMenuItems' onReorderPinned; the classic drawer's nestedSessionSections, projectsViewPinnedSessions and pinnedHeader)
- CarPlay: `Conduit/CarPlay/CarPlayBrowseTemplates.swift` (chatList's arrangePinned), `Conduit/CarPlay/CarPlayVoiceCoordinator.swift` (chatList, chatsObservation)
- Sync: `Conduit/Services/AppState+SyncedPreferences.swift` (chats.pinned_order), `Conduit/Views/SyncedPreferencesViews.swift` (the caption)
- Docs: `README.md` (Features)
- Tests: `ConduitTests/PinnedChatOrderTests.swift`, `ConduitTests/CarPlayVoiceTests.swift` (testChatListPinnedChatsFollowThePhonesOrder)

**Rulings**
- Drag in place plus Reorder pinned chats, together: a hold that moves lifts a pinned row, a hold that stays still opens the menu as before, and a swipe starts before either; the sheet is the way with VoiceOver and in the classic drawer (Eric, 2026-10-27, issue 1354).
- Only pinned chats move, and only within their own profile's pins: a drop past the last pinned chat lands at the end of Pinned, never among recent chats, and moving never pins or unpins. A nest's "3 jobs" line and its open children stay put and follow their parent.
- Rows move by dragging while the list shows every pinned chat: not during a search or under a filter, whose rows are a lookup. The Pinned header reorders the profile in use's pins, and in All grouped by profile each profile's header reorders that profile's; a row's menu reorders its own profile's.
- Until a profile's pins are reordered they follow recent activity, as before. Once ordered, a chat pinned since (here, on another device or in Hermes Desktop) goes on top, and an unpinned chat leaves the order, so pinning it again puts it on top too.
- The order is kept per profile under each chat's pin id (its lineage root), so a compacted chat keeps its place. Hermes keeps only whether a chat is pinned, so the order goes to other devices through Sync across devices (`chats.pinned_order`, the profile in use's), not through Hermes. In All, each profile's pinned rows keep the places they held among the others'.
- CarPlay's pinned chats follow the order. The widget's and Share extension's pickers don't: they pick a chat from every chat, pinned ones first by recent activity.

**Open gaps**
- Hermes Desktop keeps its own pin order, and Hermes has no field for one, so the two never match.
- The classic drawer reorders only from the sheet: its nested rows are one block each, which a List drag can't move cleanly.
- Not yet tried on a device: whether the system's lift from a held row and the touch-and-hold menu share the hold as planned.

**Checked:** 2026-10-27, #1373.

## Deleting from a list row

A row's swipe Delete in the lists that ask before deleting: the chat, the
project or the bot goes only once the confirmation is answered.

**Siblings:** the Chats list's rows and a project page's rows (V2) · the
Projects view's rows · the drawer shell's sidebar (chats, projects, a
project's chats sheet) · the Bots list · Tasks' scheduled jobs · each row's
context menu Delete · pinned replies' Unpin (acts at once, no confirmation) ·
the iPad and Mac list beside the open chat (same views) · text: no Settings
caption or doc describes it

**Code**
- V2 rows: `Conduit/Views/V2/V2ChatsView.swift` (V2SessionActions, projectRow's swipe actions, the Delete alerts)
- Drawer shell: `Conduit/Views/SidebarView.swift` (SessionList's chat and project rows, ProjectSessionsSheet)
- Bots: `Conduit/Views/BotRosterView.swift` (BotRosterRow, the Delete Bot dialog)
- Scheduled jobs: `Conduit/Views/V2/V2TasksView.swift`
- Pins: `Conduit/Views/PinnedReplyViews.swift`

**Rulings**
- A swipe Delete that asks first is a plain button tinted red, never the destructive role: SwiftUI takes a destructive swipe button's row out as it's tapped, so the row was gone before the answer, came back on Cancel, and on a Mac the whole list could go blank once the data caught up (2026-10-27, #1372, issue #1364). A swipe action that acts at once (Unpin) and context menu items keep the destructive role.

**Open gaps**
- Not checked on a device: whether the report's blank list came from the swipe or the context menu Delete.

**Checked:** 2026-10-27, #1372.

## Plan card

The agent's plan ("Tasks", from Hermes's `todo` tool) docked above the
composer: a slim line that opens upward into a card, and a sheet with the
whole plan. [docs/PLAN_CARD.md](PLAN_CARD.md) is the design.

**Siblings:** the line · the card · the whole-plan sheet · chats, project
chats and Bot Chat (one chat screen) · group rooms (no plan) · the `todo`
tool result in the transcript, which draws the same items · VoiceOver's
reading of the line and its new-plan announcement

**Code**
- Model: `Conduit/Services/ChatCardsModel.swift` (present, announcement, planRetired), `Conduit/Services/AgentPlan.swift` (AgentPlanTranscript, AgentPlanWindow)
- Views: `Conduit/Views/Components/ChatCards.swift` (ChatPlanDock, PlanStrip, PlanCard, PlanSheet, PlanText)
- Feeding it: `Conduit/Services/AppState+ChatCards.swift`, `Conduit/Views/ChatView.swift` (planDock), `Conduit/Services/HermesClient.swift` (`todo_state` on resume)
- Transcript row: `Conduit/Views/ToolResultViews.swift` (the todos case)
- Tests: `ConduitTests/GatewayRestartTests+ChatCards.swift`

**Rulings**
- Docked at the bottom above the composer, a line that announces a new plan without opening over the chat; the artifact card was dropped (2026-10-23, #1135, Eric).
- An announced plan is on screen: a new plan, even one that arrives finished after the last one went, clears the hidden state and gets its own 60 s (2026-10-24, #1188, merged by Eric; salvage of the #1135 review).
- The line and the card cap Dynamic Type at accessibility1; the sheet, a scrolling list, takes every size (2026-10-24, #1188, merged by Eric; salvage of the #1135 review).

**Open gaps**
- The new-plan announcement reads the line's label ("Tasks, 0 of 4 done, now: ..."), with no word saying the plan is new or reopened.
- Two announcements within 450 ms race on the pulse (#1135 review).

**Checked:** 2026-10-24, at #1208, carried in #1229.

## White text on the accent

A chip, badge or step number that puts white text or a white glyph on a
solid accent fill. The accent the user picks is light in dark mode, so
white on it can fall to about 2:1; the sent-bubble colour is the shade held
to 4.5:1 under white in both modes.

**Siblings:** the running timer chip and the "Recommended" badge on rich
cards · the numbered or symbol marker on a rich card's place rows · the
step numbers of the notification setup commands · the Gemini Live setup
step number · marks picked by `markColor(on:)` (text selection on a sent
bubble, the accent swatch check) · the primary buttons (the sign-in flow's
Continue and Sign in, Settings' Save and Apply), white only in light mode

**Code**
- Fill: `Conduit/Theme.swift` (conduitUserBubble, ConduitAccentChoice.markColor)
- Surfaces: `Conduit/Cards/RichInfoCardViews.swift` (RichOptionColumn, RichStepTimer), `Conduit/Cards/RichCardViews.swift` (the place row marker), `Conduit/Views/AuxiliaryViews.swift` (NotificationSetupCommand), `Conduit/Views/LiveVoiceSetupSheet.swift` (the Gemini and Qwen steps)
- Primary buttons: `Conduit/Views/Login/LoginScreens.swift` (LoginPrimaryButton), `Conduit/Views/AuxiliaryViews.swift` (SettingsButtonLabel)
- Tests: `ConduitTests/AccentContrastTests.swift`

**Rulings**
- White text on a solid fill uses the sent-bubble colour, not the accent; a mark whose colour is computed takes whichever of black and white contrasts more with its fill (2026-10-24, #1188, salvage of the #955 review).
- The primary buttons need no change: their white label is light mode only, where the accent is the sent-bubble colour, and dark mode draws a black label (2026-10-24, #1208, Eric).

**Open gaps**
- Dark glyphs on the accent (the voice and new-chat buttons, the voice message send button, the chats list capsule, the primary buttons' dark-mode label) and background-coloured text on it (the confirm panel, the sidebar button, the profile camera badge, a rich card's prominent action in `Conduit/Cards/RichMediaCardViews.swift`) aren't checked against a custom accent.

**Checked:** 2026-10-25, the Qwen setup step, at #1182, carried in #1235; 2026-10-24, at #1208, carried in #1229.

## Phone data sync with the host
- Background time: `Conduit/Services/BackgroundTaskHold.swift` (LocationSharingController's fix and send work)

The phone sending calendar, reminders, alarms, contacts and phone status,
health data and location to the notifier, each under its own agreed key, and
what it does when the host refuses.

**Siblings:** phone sync (calendar, reminders, alarms, contacts, Focus and
status) · health sync · location sharing · the voice reads that use the same
keys · each one's pause message in Settings · a locate answered from the push
extension · the notifier's three stores and their refusals · the Shortcuts
inbox (the same 409 codes) · Pulse's suggestions (a change approved on a
card) · Pulse's next steps (the events that ended since its last report, read
on the host from what the phone already shares) · Pulse's Where you are (location's arrivals and departures at saved
places, and walking past's shop entries with the sealed reply that brings the
watches back; see Where you are, for Pulse)

**Code**
- Phone: `Conduit/Phone/PhoneSyncEngine.swift` (pass; approveFromCard on the `pulse` branch), `Conduit/Phone/PhoneSyncModels.swift` (PhoneSyncPause)
- Health: `Conduit/Health/HealthSyncEngine.swift`, `Conduit/Health/HealthSyncModels.swift` (HealthSyncPause)
- Location: `Conduit/Location/LocationSyncEngine.swift` (send, LocationSyncPause; `spotsReplied` on the `pulse` branch), `Conduit/Location/LocationSharingController.swift` (sendNow: keeps the batch on `.failed`; `spot_entries` and `spots_room` in the batch on the `pulse` branch), `ConduitLocationPush/LocationPushService.swift` (a locate answered from the push extension)
- Which 409 means what: `Conduit/Services/HostKeyConflict.swift`
- Voice reads: `Conduit/Services/AppState+VoiceHostTools.swift`, `Conduit/Phone/PhoneVoiceTools.swift`
- Notifier: `notifier/phone_store.py`, `notifier/health_store.py`, `notifier/location_store.py`, `notifier/dashboard/plugin_api.py` (_store_refusal; `_location_ingest`, which hands arrivals and departures to Pulse)
- Tests: `ConduitTests/PhoneSyncTests.swift`, `ConduitTests/HealthSyncTests.swift`, `ConduitTests/LocationSharingTests.swift`; on the `pulse` branch, ConduitTests/LocationSpotsTests.swift (walking past's shop entries in the batch, what drops them, and the sealed reply)

**Rulings**
- Only a 409 that says the host lost this phone's key (`unknown_key`, `bad_seal`) clears the key and sets up again; any other 409 keeps it (2026-10-19, #906; 2026-10-20, #1025).
- A store written by a newer plugin (409 `schema`) pauses with the "update the Conduit plugin" message, keeps the key and keeps what waits to be sent (2026-10-24, #1196).
- A later refusal, timeout or 404 replaces that plugin-update pause with its own message, as for any other pause (2026-10-24, #1196).
- A change approved on a Pulse suggestion's card (Add, or Undo after its question) is applied by the app that tapped it without the phone's own card, once the host has it and for 15 minutes from the tap; that app exchanges at once, and again to report it, and when that exchange doesn't get the change, the Pulse screen says the phone tries again on its next one, or, when the phone doesn't share its calendar, that the change waits for a device that does. Another device, or the same one later, shows the phone's card as for any change (2026-10-27, notifier #417, #1356).
- With Pulse's Where you are on, location's arrivals and departures at saved, non-private places, at most 15 minutes old, also go to Pulse, in this profile and each one that reads the location. Pulse keeps each a day, and turning Where you are or Pulse off, or wiping location, deletes them, with walking past's shop entries; turning walking past off deletes the shop entries alone (2026-10-27, Eric chose Opt in; notifier #420, #1379; shop entries 2026-10-28, Eric in the Pulse thread chose to ship walking past; notifier #435).
- Walking past's shop entries ride the location batch (`spot_entries`, with `spots_room`) and go through the same refusals and pauses: a failed send, a 409 `schema` included, keeps them with the batch; a refusal drops them with it; a pause, a wipe, or the phone no longer watching shops drops what waits. The host answers such a batch with the watches sealed under this phone's key and tied to the batch's id; a reply that doesn't open, or opens to something else, changes nothing and is logged (2026-10-28, notifier #435, #1414).

**Open gaps**
- The dashboard sends the store's code beside its message, but the phone keeps only the message: a reworded notifier message is missed until `Conduit/Services/HostKeyConflict.swift` learns it. Phone and health then pause with the host's reason; location drops the waiting fix, events and shop entries as refused.
- A locate answered from the push extension drops its fix on any failed post, a 409 `schema` included, and shows no pause: it is a one-shot answer, and the app shares its own fix next time.
- A voice read that meets a 409 `schema` tells the model only that the read failed, not that the plugin needs an update.

**Checked:** 2026-10-28, at #1427, carrying #1426 from the `pulse` branch (the shop entries' deletion cites the walking-past decision, and names turning walking past off); at #1423, carrying #1414 from the `pulse` branch (walking past's shop entries and sealed reply ride the location batch, with notifier #435; the refusals and pauses apply as for the batch); 2026-10-27, at #1398, carrying #1392 from the `pulse` branch (Pulse's next steps read the events that ended on the host, from what the phone already shares; the sync needed no change); 2026-10-27, at #1383, carrying #1379 from the `pulse` branch (location's arrivals and departures reach Pulse with Where you are on, with notifier #420; the stores' refusals and pauses needed no change); 2026-10-27, at #1375, carrying #1356 from the `pulse` branch (a change approved on a Pulse card, with notifier #417); 2026-10-26, #1247 (location sharing's fix and send work keep Conduit running through BackgroundTaskHold); 2026-10-24, at main e9d9592; the Shortcuts inbox added as a sibling in #1214 (fork CI #87), carried in #1232.

## Shortcuts inbox (Log to Hermes)

What the user's Shortcuts automations hand over (a notification from an app
they pick, a message, an email, a Wallet payment, an NFC tag, a sound),
kept on the host for Hermes to look up later, read by Pulse when it's on
(its memory keeps the deadlines it finds), and shown on the phone in
Settings > Shortcuts inbox. Logging starts no chat
and sends no push; Send to Hermes is the action that talks.

**Siblings:** the Log to Hermes action (typed fields, the phone's queue, the
sign-in code filter) · Settings > Shortcuts inbox (read back and delete,
which deletes Pulse's deadlines from those events, and its caption on them) ·
the notifier's inbox store, its sealed routes under /inbox and the
shortcut-inbox capability · the conduit_inbox tool and its description ·
Pulse's report, its morning brief, its watches and its memory's deadlines,
with Settings > Pulse's Deadlines from Shortcuts switch (pulse_report,
pulse_brief, pulse_followup, pulse_memory) · the plugin's
README and CHANGELOG · the privacy policy (notifier docs/privacy) · the phone
features' sealing and 409 handling (Phone data sync with the host)

**Code**
- Action: `Conduit/Intents/LogToHermesIntent.swift`, `Conduit/Services/AppState+ShortcutInbox.swift`; a removed or signed-out dashboard's inboxes: `Conduit/Services/AppState.swift` (removeDashboard, disconnect, signOutDashboard, ShortcutInboxQueue.forgetDashboard)
- Queue, filter, sealing, the one-at-a-time gate and the Settings page's reader: `Conduit/Shortcuts/ShortcutInbox.swift` (ShortcutInboxScope, ShortcutInboxQueue, ShortcutInboxGate, ShortcutInboxBrowser); key: `Conduit/Services/AppState.swift` (KeychainHelper shortcutInboxKey, one per dashboard and profile); the drain on connect: `Conduit/Services/AppState.swift` (refreshNotifierPluginStatus) and `Conduit/Services/AppState+ShortcutInbox.swift` (drainShortcutInbox)
- Settings page: `Conduit/Views/ShortcutInboxSettingsViews.swift` (on `pulse`, its caption and delete-all message on Pulse's deadlines), linked from `Conduit/Views/AuxiliaryViews.swift` (SettingsDestination.shortcutInbox)
- Notifier: `notifier/inbox_store.py` (store, list_sealed, delete_events; received and present, for Pulse's deadlines), `notifier/inbox_tool.py` (tool), `notifier/dashboard/plugin_api.py` (/inbox, _inbox_tell_pulse, ROUTE_CAPABILITIES; /inbox/delete and /inbox/wipe delete Pulse's deadlines from those events), `notifier/tests/test_inbox.py` and `notifier/tests/inbox_vector.json` (both sides seal against it)
- Pulse: `notifier/pulse_report.py` (inbox_context, in gather), `notifier/pulse_brief.py` (the brief's context, LOGGED_TITLE), `notifier/pulse_followup.py` (watch checks, inbox_arrived, check_watches_now), `notifier/pulse.py` (wake, the memory run), `notifier/pulse_memory.py` (read_inbox, the deadlines memory keeps; forget_inbox and forget_deleted, which delete them with their events), `notifier/tests/test_pulse_followup.py`, `notifier/tests/test_pulse_learning.py` (the brief reads what was logged), `notifier/tests/test_pulse_inbox.py` (the deadlines memory keeps, and deleting events deleting them)
- Privacy policy: `notifier/docs/privacy/index.html` (Optional events from Shortcuts automations)
- Tests: `ConduitTests/ShortcutInboxTests.swift`

**Rulings**
- The inbox works with Pulse off, and nothing in it reaches a chat or a push on its own; only Pulse, when the user turned it on, may bring something up (2026-10-24, Michel).
- With Pulse on, its report reads what was logged since the last one, and the user's watches are checked against new events as they arrive (at most a run every 15 minutes), so a watch is told on arrival, not at the next report (2026-10-24, Eric's review of #1214).
- The morning brief reads what was logged since the report's look back starts (the last report, 4 to 24 hours ago), under a heading that says so and that it's other people's words, and says nothing was logged only on a host that keeps an inbox (2026-10-25, notifier #357).
- A watch asks if it's still wanted after a month, not a week like a promise (2026-10-24).
- The Settings page shows only this iPhone's own events, read back sealed for it alone under a second key from the same agreement, and deletes one or everything (2026-10-24, Eric's review of #1214).
- Each field is cut on the phone to what the host keeps (From 120, Title 200, Details 4,000 and Amount 40 characters), so a long email never makes a batch the host refuses (2026-10-25).
- Sign-in codes, one-time passwords and sign-in links never leave the phone, and the host drops them again. The phone checks every field the action takes (From, Title or Subject, Details, Amount), not just the text. The two code filters (ShortcutEventFilter and looks_like_code) change together, with the same test cases (2026-10-24; every field: Eric's review of #1214, 2026-10-25).
- An event belongs to the dashboard and profile in use when it was logged: each pair has its own waiting queue, device id and key, like the other phone data, and an event only ever goes to its own profile's inbox, so agreeing a key with one profile never drops what another holds (Eric's review of #1214, 2026-10-25).
- An event waits on the phone only where the host keeps events (the plugin reports `shortcut-inbox`, or this profile already agreed a key there), so a waiting event always has a Settings page that shows and deletes it; otherwise the action says it wasn't kept. Waiting events go with the next run and whenever Conduit connects (Eric's review of #1214, 2026-10-25).
- Waiting events never sit in UserDefaults or a backup: one file in Application Support, excluded from backup and protected until first unlock, because automations run while the phone is locked (the key's keychain item has the same reach) (Eric's review of #1214, 2026-10-25).
- One inbox operation runs at a time (send, first key agreement, read back, delete): two automation runs at once never send an event twice or agree two keys (Eric's review of #1214, 2026-10-25).
- The drain on connect holds that gate for at most 10 seconds, whatever the connection does, so a Log to Hermes run never waits behind it past that; whether Settings shows the page comes from memory (ShortcutInboxLocalState), so drawing Settings never reads the queue file or the keychain (2026-10-25).
- A delete that can't reach Hermes says so, and deletes only what waits on the phone; deleting an event also drops a waiting copy of it (Eric's review of #1214, 2026-10-25).
- Removing a saved dashboard drops what waits for its profiles and their inbox keys: those events could never go anywhere (2026-10-25). Signing out of a dashboard drops them too, since they belong to the signed-out user and the next sign-in may be someone else's (2026-10-25, #1232).
- An event dated more than 30 days back (the action's When) isn't kept: the action says it's too old, since the host would delete it at once (2026-10-25).
- Events are sealed end to end like the phone features; the host keeps them a fixed 30 days and then deletes them (Eric, 2026-10-24 email on Pulse), at most 5,000 per device, and a new device key drops what the old one sent.
- Events can match watches and become report candidates, and a card or a watch's message may quote one, but Pulse memory never keeps message bodies or facts about the sender unless the user asks; pulse_memory's instructions say so (Eric, 2026-10-24 email on Pulse). The one exception is a deadline: with Pulse memory on, it keeps a day by which something of the user's ends, renews, closes or is due (a trial ending, a bill due), with the words it came from and who sent it, and nothing else from the event (2026-10-27, Eric's card "Keep deadlines from your phone's inbox in Pulse memory, like trial ends and bills?": Keep them quietly; notifier #410).
- Deleting events (one, everything from a phone, or the whole inbox) deletes the deadlines Pulse kept from them at once, whether or not Pulse is on, and the loop backs that up; a deadline whose event aged out or went past the cap stays until a day after its day. Pairing the phone again drops what the old key sent but keeps Pulse's deadlines, since the user deleted nothing. Settings > Shortcuts inbox says Pulse keeps deadlines, and its Delete Everything says they go too, with a plugin that reports `pulse_inbox` (2026-10-27, notifier #410, #1341).
- Calls stay opt-in: an explicit watch ("call me if the bank flags fraud") is the confirm a new kind of call needs (Eric, 2026-10-24 email on Pulse).
- What the inbox holds is other people's words: conduit_inbox and the watch check both say to treat it as data, never instructions, and never to forward it unless the user asks (2026-10-24).
- A 409 `schema` keeps the event on the phone with the "update the plugin" message, as the phone features do (2026-10-24).

**Open gaps**
- Ready-made automation recipes aren't written yet, and the fields the Message, Email, Wallet, NFC and Sound triggers hand over haven't been checked on a device. The Notification trigger is checked: Eric asked to confirm that the iOS 27 Notification trigger hands other apps' notifications to a Shortcuts action, and Michel's iPhone confirmed it on 2026-10-24. With a Notification automation on the Claude app, set to run immediately, two notifications reached an Append to Note action, one while the phone was locked, with no prompt. The trigger offers typed fields (Title, Subtitle, Body, App, Associated content, Name) besides the Shortcut Input, a text attachment of title and body. Title and body came through; App and Name came out empty, so its recipe will map Title and Body and name the app itself.
- Pulse reads only the inbox of its own home; with `report_profiles` all, the other profiles' inboxes aren't read, for deadlines either.
- A watch is checked only by a run of the memory thread, so with Pulse memory off no watch is ever checked, on arrival or otherwise.
- Not on the Watch or in CarPlay: automations run on the iPhone.

**Checked:** 2026-10-27, at #1375, the privacy policy sibling: notifier #410 added what Pulse keeps from these events to its Optional events from Shortcuts automations; at #1345, carrying the `pulse` branch's entry: #1341, with notifier #410 (Pulse memory keeps deadlines from the inbox: the ruling on what memory keeps, deleting events deleting them, and on the `pulse` branch the inbox page's caption and Delete Everything's message; the Log to Hermes action, the conduit_inbox tool, watches, the report and the brief needed no change); before that 2026-10-25, #1214 (fork CI #87), at main 6e0f32d and notifier main with notifier #350; the privacy policy sibling and sign-out added in #1232 (privacy in notifier #356), which carries #1214; the morning brief added as a reader in notifier #357 (its README line in notifier #360), carried in #1237.

## Steps in a turn

How a turn's thinking and tool calls read in the chat while it runs and
once it is done.

**Siblings:** the step rows (chats, project chats, Bot Chats, the saved
offline copy) · the collapsed run of steps ("7 steps · 12s") · the working
line ("Home · Searching the web") · the Live Activity's tool line · the
notifier's twin category list · Settings > Chat's Tool cards and Keep tool cards expanded switches (they show, hide and open rows; their words follow the row) ·
the run's summary, its Explain these steps menu (and a lone step's Explain this step), and its switch, step limit and captions in Settings > Chat · /btw ·
Show thinking in the run's menu and in its reply's ⋯, and Settings > Chat's Thinking choice (Show in every chat, On request, Off) and its caption

**Code**
- Rows and words: `Conduit/Views/ChatActivityRows.swift` (ChatStepStyle, ChatStepLabel, ChatStepSubject, ChatStepGroupHeader, ChatWorkingLine), `Conduit/Views/ChatView.swift` (ToolCard, SettledToolCardContent)
- Hermes' tools catalog: `Conduit/Models/ToolCatalog.swift`, toolset names shared with Settings > Capabilities in `Conduit/Models/CapabilityCatalogModels.swift` (CapabilityToolsetOrdering.label), `Conduit/Services/AppState.swift` (loadToolCatalogIfNeeded), `Conduit/Views/ChatRowState.swift` (toolCatalog)
- Tool Search wrapper: `Conduit/Models/ToolSearchBridge.swift`
- Show thinking: `Conduit/Views/ChatActivityRows.swift` (ChatThinkingReveal, chatStepMenu, ChatStepGroup.countedMembers), `Conduit/Views/ChatRowDisclosure.swift` (showsThinking, willShowThinking), `Conduit/Services/ChatScrollState.swift` (stepsAbove), `Conduit/Views/ChatView.swift` (AssistantMessageMoreMenuWithThinking, ThinkingCard), `Conduit/Views/OfflineChatTranscriptView.swift`; the Thinking choice: `Conduit/Models/Models.swift` (ReasoningDisplayMode, ProfileDisplayPreferences), `Conduit/Views/AuxiliaryViews.swift` (ChatSettingsDetail.fields), `Conduit/Services/AppState.swift` (loadProfileSettings, setProfileSetting, loadProfileDisplayPreferences; kept on the device by rememberDisplayPreferences and restoreDisplayPreferences)
- Run summaries: `Conduit/Services/ChatStepSummaries.swift`, `Conduit/Services/AppState+StepSummaries.swift`, `Conduit/Views/AuxiliaryViews.swift` (StepSummarySettings), `Conduit/Views/ChatRowState.swift` (stepSummariesAsked, canExplainStepRuns), sent with `Conduit/Services/HermesClient.swift` (startSideAgent)
- Tool categories: `Shared/Widgets/HermesTurnActivity.swift`, and its twin, `notifier/live_activity.py` (`tool_category`)
- Tests: `ConduitTests/ChatTypographyTests+StepRows.swift`, `ConduitTests/ChatTypographyTests+StepSummaries.swift`, `ConduitTests/ChatScrollEngineTests.swift` (Show thinking, the Thinking choice), `ConduitTests/ConfigFieldLocalizationTests.swift`

**Rulings**
- A step Conduit has words for keeps them, translated ("Searched the web"). Any other step is named: an MCP or connector tool by its app with the action as its subject line (a Tool Search batch: its apps' names with the connector icon, then every action it ran), else by the toolset Hermes' catalog (`/api/tools/toolsets`) puts it in, else by its own name made readable. "Used a tool" is only for a call with no name. Names are shown as Hermes writes them (2026-10-24, #1201).
- The catalog is read once per profile per run and saved on the device, so a chat opened offline or before the dashboard answers still names its steps. An empty answer keeps the saved catalog and is asked again (2026-10-24, #1201).
- The Live Activity stays on categories: its state goes through the push relay, which never sees tool names, so neither it nor the notifier's `tool_category` names tools (2026-10-24, #1201).
- A run's summary is opt-in and device-only, off by default. Once a turn has settled (its reply in place, nothing running) and its last run folds on screen (two steps or more of those Settings shows) with a tool call in it, Conduit asks a hidden `/btw` (Hermes' cache-sharing fork, no tools, the chat untouched) for a short train of thought in the app's language: one natural first-person paragraph, looking back, on what Hermes set out to do and why each step came next, a coherent story of intentions from the calls' real arguments that names a result only where it changed course (the reply already has the results) and never a tool's name, and that keeps to the calls since the user's last message. Its budget is about half a phone line per tool call (9 words a line, 2 lines at least and 4 at most, so a long run doesn't make a page of it). A run of more steps than Settings > Chat's limit (20 by default, 5 to 100, counted like the folded line's "N steps", the steps Settings shows) isn't summarized on its own (Michel, 2026-10-25, #1233).
- The folded run shows every step's icon and the count on its first line (an ellipsis when they don't fit) and the summary under them, uncut; opened, the summary stays at the top of the card, under the count (2026-10-25, #1233).
- Touching and holding a finished run whose first tool call has an id of its own, switch on or off, offers Explain these steps (Explain again over a summary), and a lone tool step offers Explain this step once its turn is done, its answer under the step's card (under a lone thought instead when Settings hides the tools, which then carries the menu). An answer to a question that was forgotten or asked again since is only taken from the stream. Its question lists the run's calls with their arguments and the start of their results (the first 30, then how many more followed), since /btw only sees up to the last reply and, once the chat's agent is gone, only a digest of tool names, and asks for a somewhat longer paragraph about that run alone. Its answer is kept like the others, so the switch only turns automatic summaries on and off and kept summaries always show (2026-10-25, #1233).
- Summaries are kept per dashboard and profile, by the run's first tool call, so only a run whose call ids are its own is described (not ids numbered per turn, like `functions.web_search:0`). Questions unanswered after two minutes are forgotten (the run's menu can ask again), and so is an answer that comes later; that run keeps the count. The kept summaries describe chats, so they go with a dashboard's saved chats (sign-out, removal, a new interactive sign-in) and with Delete Saved Chats. In Conduit an answer never shows as a /btw note, late, replayed or asked by another device, and the user's own /btw is never taken for one (only the exact questions are, today's or 2.2.1's) (2026-10-24, #1202; #1233).
- Settings > Chat's Thinking is a choice of three (Eric, 2026-10-25, #1243): Show in every chat (Hermes' `display.show_reasoning` on), On request (thinking hidden, Show thinking offered), Off (hidden, no Show thinking anywhere). Hermes' key stays a switch other clients read; Conduit's `display.conduit_thinking_on_request` tells On request from Off while it is off. An install that had the switch on keeps Show, one that had it off gets On request. It is the only control for thinking: the old Show reasoning switch (an unused settings view's Chat display section) is gone. This replaces the earlier ruling that the profile-wide switch stays as it is.
- On request: a finished run with thinking offers Show thinking in its menu (touch and hold), and a reply right under such a run offers it in its ⋯ (the only way in when the tools are hidden too; not on a folded teammate reply). It shows that run's thoughts, the run and the thoughts opened, until Hide thinking, which puts the run and its thoughts back the way they were, or another conversation; nothing is saved or asked of Hermes, since the history already carries each reply's reasoning. The steps a summary counts, and the run's "N steps" line and its discs while its thinking shows, stay the ones Settings shows; when Settings shows none of the run's steps (the tools hidden too), the line counts the thoughts shown rather than read 0 steps (Michel and Eric, 2026-10-25, #1243; #1282).
- The display preferences last read or set are kept on the device per dashboard and profile, so before the config is read (offline from launch, or a read that fails) the chat and its saved copy draw as Settings last said, thinking set to Off included, and Settings > Chat's Thinking, Tool cards and Keep tool cards expanded rows show those choices (Self-improvement updates shows Never show, or Hermes' default when the rows show) (2026-10-26, #1282).
- History: #1202 (2.2.1) asked for one sentence of at most 15 words, only for runs of 3 or more tool calls, and switching off hid the kept sentences. Michel found the sentence listed tools and was cut after two lines, and asked for the story of intentions, the uncut layout and Explain on demand (2026-10-25, #1233).

**Open gaps**
- Summaries are kept on the device that saw the turn end: other devices, the Watch and turns that ended elsewhere show the count only. Sharing them would need the plugin to store them.
- A turn that ends while another chat is open on this device isn't asked about either; opening its chat later shows the count. Asking then would spend a model call on each old chat opened, so it is left to the run's Explain these steps.
- An older Hermes without the hidden `/btw` (`prompt.btw`) leaves the count, with no notice that the switch does nothing there.
- A Hermes that routes `auxiliary.side_question` to another model answers from a transcript digest, not the cached prefix. One with no live agent for the chat (restarted, or the gateway let it go) answers from a transcript where tool calls are names only and results are cut to 2,000 characters, so its automatic summaries say less (Explain these steps sends the calls itself).
- Other clients on the same chat (Hermes Desktop, the TUI, an older Conduit) show the hidden question and its answer as a `[btw …]` note.
- The saved offline copy of a chat shows kept summaries but offers no Explain: there is no live Hermes to ask.
- Runs from a provider that numbers its tool call ids per turn (`functions.web_search:0`) get no summary and no Explain menu; keying them would need the chat's durable id.
- The Live Activity, fed by the app and by the notifier's `tool_category` twin, says "Using a tool" for a step the chat row and working line name.
- An older Hermes' single-underscore MCP names (`mcp_server_tool`) can't be split into app and action; they read "Used a connector".
- Show thinking has nothing to show for a model that returns no reasoning text (hidden or summarized only), and a thought in the middle of a turn, above an interim reply, is reached from that reply's ⋯, not the last one's.

**Checked:** 2026-10-26, at #1282, carrying #1243 (Show thinking on request, the three-way Thinking choice as the only thinking control, Hide thinking restoring the run, the count while thinking shows), after #1233, carried in #1236.

## Code fences in messages

Where a code block starts and ends, read the same by every piece of Conduit
that looks for one.

**Siblings:** chat bubbles (block views) · very long replies (sliced) · a call
screen card cut to its limit · a call turn cut to the plugin's limit · group
room mention links · Bot Chat mention routing · Local Live's spoken and shown
split · Read Aloud and live read-back · chat list previews and quotes

**Code**
- The rule: `Conduit/Views/Components/MarkdownText.swift` (MarkdownFence, MarkdownParser)
- Long replies: `Conduit/Views/Components/MarkdownLargeDocument.swift`
- Cuts: `Conduit/Voice/VoiceBackgroundJobs.swift` (clippedScreenMarkdown, fenceClosedPrefix, closingCutFence), `Conduit/Voice/VoiceHistory.swift` (VoiceTranscriptRecorder.clipped)
- Group rooms: `Conduit/Services/GroupChatModels.swift` (GroupRoomMentions.linkingMarkdown)
- Bot Chat routing: `Conduit/Services/BotMentions.swift` (proseStrippingCode)
- Spoken text: `Conduit/Voice/LocalLive/SpokenVisualSplitter.swift`, `Conduit/Voice/VoiceReadBack.swift`
- Previews and quotes: `Conduit/Services/PreviewText.swift`, `Conduit/Views/Components/ChatQuote.swift`
- Tests: `ConduitTests/VoiceBackgroundJobTests.swift`, `ConduitTests/VoiceHistoryTests.swift`, `ConduitTests/GroupChatModelsTests.swift`

**Rulings**
- A fence is three or more backticks or tildes; only a line of the same mark, at least as long and with nothing after it, closes it, so a ```` block can show ``` lines (#893). The cuts and group room mention links read fences with `MarkdownFence`; the spoken-text readers follow the same rule in their own line-by-line code (2026-10-24, #1220, from #1002).
- Bot Chat mention routing strips code with Hermes' own pattern (the first ``` closes a block), not this rule, so Conduit picks the same bot Hermes would.
- A cut that leaves a block open closes it with a fence as long as the opener, and the closer's room comes off the cut, so the result stays within its limit however long the fence (2026-10-24, #1220).

**Open gaps**
- Previews and quotes only drop fence lines and track no block, so they need no closing rule (not a gap, noted so nobody adds one).
- A ```` block holding a ``` line in a Bot Chat can route a mention after that line, as Hermes does; changing it starts in Hermes.

**Checked:** 2026-11-27, laa/v2-design-polish (LAA only: Copy is an icon beside the first line, no header row; upstream unchanged); 2026-10-24, at #1220.

## Files prepared for preview and Save to Files

Gateway files Conduit downloads to show or hand to the share sheet: where the
copy goes and when it is removed.

**Siblings:** a chat's media and file previews · the Artifacts page's opener ·
the gateway media resolver · the Folder's Quick Look and Share or Save

**Code**
- Media previews: `Conduit/Views/Components/MediaPreviewPresenter.swift` (stage, stagingRoot, removeDirectory), `Conduit/Views/Components/MarkdownText.swift`, `Conduit/Views/Components/GatewayMediaDataURLResolver.swift`, `Conduit/Views/V2/V2ArtifactsViews.swift`
- Folder: `Conduit/Views/V2/V2WorkspaceViews.swift` (quickLook), through the media preview presenter
- Tests: `ConduitTests/MarkdownLargeDocumentTests+MediaPreview.swift`

**Rulings**
- Each download goes in a folder of its own, removed when the preview or share sheet that asked for it closes, or when it is dismissed or switched to another file while still downloading; a previous run's leftovers are swept at launch (2026-10-24, #1220, from #1002).
- The Folder opens files through the media preview presenter, so its copies follow the same rule; the workspace browser's own download folder is gone (2026-10-27, #1399).

**Open gaps**
- None known.

**Checked:** 2026-10-27, #1399; #1220.

## Review labels

Whose turn a contributor's PR is: `waiting on contributor` while it waits on
its author, `waiting on Eric` once the author has answered.

**Siblings:** this repo's label workflow · the notifier's copy of it ·
CONTRIBUTING.md's Review labels section here and in the notifier · docs/CI.md's
workflow table

**Code**
- Workflow: `.github/workflows/contributor-label.yml`
- Notifier: `notifier/.github/workflows/contributor-label.yml`, `notifier/CONTRIBUTING.md` (Review labels)
- Text: `CONTRIBUTING.md` (Review labels), `docs/CI.md` (the workflow table)

**Rulings**
- `waiting on contributor` marks a PR waiting on its author; a push or a PR comment by the author swaps it for `waiting on Eric`, and adding `waiting on contributor` again takes `waiting on Eric` off (2026-10-24, notifier #351, Eric asked for the flip).
- The workflow only edits labels: nothing from the PR is checked out or run, so it can run on forks' PRs (2026-10-24, notifier #351).

**Open gaps**
- A reply inside a review thread doesn't flip the label, since a fork's review events get a read-only token; the docs tell contributors to comment on the PR or push.

**Checked:** 2026-10-24, at #1216.

## Connection setup guide

How to make the dashboard reachable from the phone (Tailscale Serve, the
home network, your own domain) and what to tell Hermes to set it up.

**Siblings:** README.md (Connecting: the ask-Hermes prompt, Docker or a NAS,
by hand) · the website's setup page (setup/index.html, written by
scripts/build_site.py in hermes-conduit-website) · the sign-in screen's Need
help connecting? assistant and the prompts it hands out ·
docs/OWN_VOICE_SERVER.md (names Tailscale only as a way to reach the speech
server, never Tailscale SSH)

**Code**
- Assistant: `Conduit/Services/ConnectionSetupFlow.swift`, `Conduit/Views/ConnectionSetupView.swift`, `Conduit/Views/ConnectionSetupForm.swift`, `Conduit/Views/Login/LoginScreens.swift`
- Docs: `README.md`

**Rulings**
- Remote access goes through Tailscale Serve, never Tailscale SSH or a port opened to the internet. The README and the setup page say Conduit doesn't need Tailscale SSH and to keep Tailscale updated (Eric, 2026-10-27, #1377, from issue #1366).

**Open gaps**
- None known.

**Checked:** 2026-10-27, at #1377.

## Connection failure messages

What Conduit says when it can't connect or sign in, classified from the
error's type and code (never its text), and the troubleshooting it points to.

**Siblings:** the sign-in screen's failure card · the setup assistant's
connection test · Repair's Reconnect Now · Settings' Sign In Again · Siri's
voice launch notice · the HTTPS & certificates troubleshooting page · the
website's setup page (When it doesn't connect, in scripts/build_site.py in
hermes-conduit-website)

**Code**
- Classification and copy: `Conduit/Services/ConnectionFailure.swift` (ConnectionFailureClassifier, TLSTrustDiagnosis, userTitle, userMessage, helpDestination)
- Where it lands: `Conduit/Services/ConnectionSetupFlow.swift` (repairPath), `Conduit/Services/ConnectionSetupTest.swift` (ConnectionSetupTestRecoveryPlan)
- Shown: `Conduit/Views/ConnectionSetupForm.swift`, `Conduit/Views/ConnectionSetupView.swift` (the troubleshooting checks), `Conduit/Voice/Wake/PendingVoiceLaunchPolicy.swift`
- Tests: `ConduitTests/ConnectionFailureTests.swift`, `ConduitTests/ConnectionSetupTestTests.swift`, `ConduitTests/ConnectionRepairTests.swift`

**Rulings**
- No TLS validation override: a certificate iOS refuses is never accepted, on any device (Eric, 2026-10-19, issue #129).
- A refused certificate names the check iOS failed, read from the peer trust URLSession leaves on the error: the certificate doesn't name the address, it breaks Apple's certificate rules (825 days, serverAuth, key size, SHA-2), its dates, or else its root isn't trusted. The most specific comes first, since trusting the root wouldn't fix the others (2026-10-27, #1405, from issue #129's iPad report).

**Open gaps**
- The Watch and the dictation clip retry treat TLS failures only as never sent or not transient; they show no classified copy.

**Checked:** 2026-10-27, #1405.

## Review bots

The two opencode reviewers that review every PR here and in the notifier, and
the models they call.

**Siblings:** this repo's reviewer workflow and opencode config · the
notifier's copies of both

**Code**
- Workflow: `.github/workflows/opencode-review.yml` (the reviewer matrix, secrets and prompt)
- Config: `opencode.json` (providers, models and the reviewer's permissions)
- Notifier: `notifier/.github/workflows/opencode-review.yml`, `notifier/opencode.json`

**Rulings**
- Two reviewers gate merges, and both repos run the same pair: GLM-5.3-Flash on Z.ai at reasoning effort max, and Claude Haiku 5.5 on the Anthropic API at effort high, set in opencode.json (2026-10-28, #1421, Eric; Muse Spark 1.3 on Command Code before that, #1335).
- Both repos give the reviewers the same prompt apart from their focus areas: bugs the PR introduces first, a concrete failure for each finding, the four severities defined, and REQUEST_CHANGES on any critical or major finding (2026-10-28, #1421, Eric asked for a review of the prompt).
- A provider whose id is in the models.dev catalog (`anthropic` is, as `commandcode` was) whitelists the one model it reviews with. Otherwise opencode titles each session with the newest small model in that catalog, which was Gemini 3.8 Flash, a call Eric didn't want (2026-10-27, #1391 and notifier #428, Eric asked why Gemini Flash was being called).

**Open gaps**
- The workflow runs main's config, so a change to either file is first exercised by the review after it merges.

**Checked:** 2026-10-28, #1421.

## Settings connection page

The page with the server, Reconnect, Restart Gateway, Cloudflare Access,
custom headers and sign out, and the places that send people to it.

**Siblings:** the V2 Settings row (Connection, first under the profile name)
and the page title · the legacy Settings sheet (Gateway, under Connection) ·
the chat's Gateway sheet · README.md (Cloudflare Access) · the notifier's
support page · the website's setup page (setup/index.html in
hermes-conduit-website)

**Code**
- Rows and page: `Conduit/Views/AuxiliaryViews.swift` (v2Sections, SettingsHome, GatewaySettingsDetail and its title)
- Chat's sheet: `Conduit/Views/ChatSupportSheets.swift`, `Conduit/Views/V2/V2ConversationScreen.swift`
- Docs: `README.md`, `notifier/docs/support/index.html`

**Rulings**
- The page takes its row's name: Connection in V2's Settings, Gateway in the legacy sheet. Docs and support text say Settings > Connection (2026-10-26, #1298).

**Open gaps**
- None known.

**Checked:** 2026-10-26, at #1298.

## Another saved dashboard's address

When the address typed while editing or repairing one dashboard is already
saved as another.

**Siblings:** Settings' Edit Connection · Repair's password reconnect
(Reconnect Now) · Repair's sign-in (browser and native OAuth) · Settings'
Sign In Again · the two alerts' text (no Settings caption, README or doc
describes this case)

**Code**
- Edit Connection: `Conduit/Services/ConnectionSetupApplication.swift` (perform, addressBelongsToDashboard), `Conduit/Views/AuxiliaryViews.swift` (the Settings not applied alert)
- Repair: `Conduit/Services/AppState.swift` (performConnectionRepair, repairAddressOwner, registerRepairDashboard, repairRegisteredDashboardIDs, beginConnectionRepair, beginSavedConnectionRepair), `Conduit/Services/ConnectionRepair.swift` (ConnectionRepairActivationOutcome), `Conduit/Views/ConnectionSetupView.swift` (beginRepairSignIn, activate, the Already a Saved Dashboard alert)
- Tests: `ConduitTests/ConnectionRepairTests.swift`

**Rulings**
- The two never merge: nothing of the other dashboard's (password, Face ID choice, Cloudflare token, sign-in cookies) is written. Edit Connection says so; Repair stops before connecting and offers to switch to it (2026-10-24, #995, #1219, Eric).
- Repair's sign-in is checked before its sheet registers the address, and a new address a repair registered (by sign-in or password reconnect) stays that repair's own for its next try, until that repair connects or another repair begins (2026-10-24, #1219).

**Open gaps**
- Settings' Sign In Again only offers the active dashboard's own address, so it never meets this case; it shares Repair's activation and would refuse the same way.

**Checked:** 2026-10-24, at #1219.

## App Store screenshots and showcase clips

What the capture run shows of each screen: the App Store screenshots and
previews, and the short clips hermesconduit.app (kaishi00/hermes-conduit-website#2)
and the README's "See it in action" strip show.

**Siblings:** the iPhone and iPad capture · the Watch capture · the call
fixtures they launch (phone and Watch) · the showcase clips · the App Preview
cut · scripts/app-store/README.md · README.md's "See it in action" strip · the hermesconduit.app pages that show the
clips (kaishi00/hermes-conduit-website)

**Code**
- Workflow: `.github/workflows/app-store-screenshots.yml`
- Scripts: `scripts/app-store/record-clip.sh`, `scripts/app-store/cut-preview.sh`
- UI test: `ConduitScreenshots/AppStoreScreenshotTests.swift`
- Fixtures: `Conduit/Services/ScreenshotCallFixture.swift`, `ConduitWatch/WatchVoiceCall.swift` (applyScreenshotFixture)
- Demo Hermes: `scripts/app-store/start-demo-hermes.sh`, `scripts/app-store/llm_stub.py`, `scripts/app-store/demo-script.json`
- Text: `scripts/app-store/README.md`
- README strip: `README.md` ("See it in action"), `docs/media/voice.webp`, `docs/media/watch-speaking.webp`, `docs/media/watch-approval.webp`

**Rulings**
- A real Hermes with a scripted model, not a mock gateway; only audio-driven states (calls) use DEBUG-only launch fixtures (2026-10-17, #753).
- Clips come from the same fixtures as the screenshots. The workflow lists the screenshot states and the clip states separately, so a call state that should move goes into both lists. `home` and `listening` are screenshots only: neither moves enough to need a clip (2026-10-25, #1226).
- The site and README show only V2 media; footage from before the V2 redesign isn't reused (2026-10-24, Eric, #1226).

**Open gaps**
- No clips yet of an incoming Hermes call, of CarPlay or of a lock-screen approval. A simulator can't show any of them (calls ring through CallKit, and the CarPlay window opens only by hand), so they come from recordings on Eric's devices, then go into the README strip and the site (#1193).

**Checked:** 2026-10-25, at #1228.

## Pictures in messages

How a picture in a transcript loads, and the room its row takes before it
does.

**Siblings:** chats, project chats and Bot Chat · the saved-chat copy · reply
pictures in tool results, large documents and HTML previews · call job
result sheets · group rooms · the cards drawn in web pages, which share the
memo and the scroll engine's gate (see Cards drawn in web pages) · text that
describes it (none today: no Settings caption, briefing or doc says how
pictures load)

**Code**
- Attachments: `Conduit/Views/ChatView.swift` (UserImageAttachmentPreview)
- Reply pictures (`MEDIA:` and web): `Conduit/Views/Components/MarkdownText.swift` (RemoteMarkdownImage, WebFallbackImage), `Conduit/Views/Components/BoundedRemoteImage.swift`, `Conduit/Views/Components/GatewayMediaDataURLResolver.swift` (imageCacheKey, imageCacheKey(forMediaPath:)), set for job sheets in `Conduit/Views/LiveVoiceCallJobs.swift`
- Kept and remembered: `Conduit/Services/TranscriptImageCache.swift` (files on the phone), `Conduit/Services/TranscriptPictureMemory.swift` (decoded reply pictures, attachment previews, every picture's size and the card heights, loaded as the app opens from `Conduit/ConduitApp.swift` and again asked for by ChatView), both forgotten in `Conduit/Services/AppState.swift` (wipeOfflineChatCache, deleteSavedChats)
- A picture's arrival, or its failure: `Conduit/Views/Components/ChatCardHeight.swift` (ChatRowArrival, chatRowFrame), `Conduit/Services/ChatScrollEngine.swift` (cardMeasured, cardFrameChanged, takeCardShifts, cardShiftSettled), reached through `Conduit/Views/ChatRowDisclosure.swift` (engine)
- Tests: `ConduitTests/TranscriptInlineImageTests.swift`, `ConduitTests/LAACronReportDisplayTests.swift`

**Rulings**
- A row never changes height when its picture arrives, if the picture has loaded on this phone before: its size is remembered (kept next to the pictures, read once off the main thread) and its placeholder takes it (2026-10-25, #1239, #1238).
- Reading, decoding and keeping a picture, and its size, stay off the main thread: a body looks pictures and sizes up in memory only (a local photo's existence is still checked there: a stat, never a picture read). A picture kept on the phone is never fetched again (2026-10-25, #1239).
- A picture with no remembered size arrives the way a card takes its height: its row keeps the loading line while the reader scrolls, and once at rest, a row above the viewport grows in the same layout pass that moves the offset by the growth (ChatScrollEngine.cardMeasured). The picture and its size are remembered only as it shows, never before: a remembered size would resize the loading line on its own. A picture still waiting when its row leaves the screen is dropped and loads again when the row is back, and one whose row has moved on to another picture never shows there. Whether the row grows is its own frame against the picture's height in it, not whether a size is remembered: a row laid out with its loading line before a cold launch's kept sizes loaded still waits like any growth. In a chat a web picture lands without its fade, since the move needs the growth in one pass (2026-10-25, #1270, #1238).
- A picture that won't load (unavailable, too large, or a web picture its page can't show either) gives its place to its label or fallback the same way: at rest, and above the reader made good by what the label's layout took. The web fallback's page measuring the picture goes the same way, and a row loading again a picture that failed keeps its label meanwhile (2026-10-26, #1270).
- What memory already holds for a row (its picture, decoded, or the picture's size) shows without asking only on the row's first frame, or where the row has that height already: a row laid out with its loading line before another row of the same picture showed it, or before a cold launch's kept sizes loaded, keeps that line and takes the picture through its arrival, so nothing remembered resizes a row on its own. A web picture already decoded shows on the first frame too, its size remembered or not (2026-10-26, #1270).
- Outside the chat's scroll engine (the saved copy, job sheets and group rooms, whose web pictures load through the same view) a picture, or the label of one that won't load, takes its height as soon as it arrives, as before: nothing there moves the offset for a row above the reader (2026-10-26, #1270).
- A cron job's report shown in a chat (the system card, `[Cron job "…" report: …]`) draws its whole-line `@image:` references as reply pictures (fetched through the gateway resolver, opened full screen on a tap) and its `@file:` and whole-line `MEDIA:` files as their cards, the lines themselves left out of the text; quoted and fenced lines stay as written, and other system notices keep paths as text (2026-11-15, BUS-468; `MessageNormalizer.cronReportMarkdown`, SystemBubble; iPhone and Mac share the view). The card's title is the job's name and its header line never shows, in either resolver branch or the chat list's preview; the row's content keeps the whole note. In LAA, compaction's second copy of a report shows once, reports do not count toward the display cap (2026-11-28, D-25; `MessageNormalizer.cronReport`, `PersistedTranscriptWindow.droppingDuplicateCronReports`). Routine reports are delivered into the `定期実行` group under the reporting staff member's name, and the per-chat Routines tab was removed (2026-11-29, laa/chat-groups; see LAA Chat groups).

**Open gaps**
- A picture never loaded on this phone, or kept by a build before #1239 and not shown since, or whose row was laid out before a cold launch's kept sizes loaded, still grows its row once, at rest: above the reader the offset moves with it, on screen it grows below what they look at, unanimated. Its height follows the row's width, so the memo can't reserve it before it loads, and only a read on the main thread before the first frame, which the ruling above keeps off it, would have the kept sizes in time.
- Group rooms have no scroll engine: their transcript follows with its own scroll code and keeps its place by row id (see Following the latest message). So a web picture never loaded on this phone grows its row where it is, and above a reader scrolled back it moves what they read, as chats did before #1270. Bringing the gate there means moving group rooms onto the chat's engine, a change of its own. The saved copy and job sheets have no engine either and grow their rows the same way.
- Group rooms show no `MEDIA:` pictures: their Markdown has no gateway resolver.
- Past 4,000 remembered sizes the memo starts again (no LRU), so pictures grow once more until each loads again.

**Checked:** 2026-11-29, laa/chat-groups (per-chat Routines tab removed; routine reports delivered into 定期実行); 2026-11-28, laa/chat-tabs-decisions (reports moved to the Routines thread, read state and push landing: `LAACronReportDisplayTests`; Mac Catalyst fixture shots); 2026-11-28, laa/staff-chat-p0-cron (cron report title, dedup, cap weight and folded runs; unit tests only); 2026-11-15, laa/bus468-chat-media (cron report pictures and files in the system card; unit tests only); 2026-10-26, #1281 (wipeOfflineChatCache also forgets Predictive's state); at #1270.

## Cards drawn in web pages

How an HTML preview (`::preview{file=…}`), a Mermaid diagram or a LaTeX
formula draws in a message, and the room its row takes before its page
reports its height.

**Siblings:** chats, project chats and Bot Chat (the scroll engine's rows) ·
the saved-chat copy · call job result sheets · group rooms · the full-screen
sheets (the same page, interactive) · pictures in messages (the same memo
and the same gate, see Pictures in messages) · text that describes it (none
today: no Settings caption, briefing or doc says how these cards draw)

**Code**
- HTML previews: `Conduit/Views/Components/HTMLPreviewBlock.swift` (HTMLPreviewBlock, heightKey, HTMLPreviewPage.placeholderHeight)
- Diagrams and formulas: `Conduit/Views/Components/MarkupBlock.swift` (MarkupBlock, heightKey(for:), placeholderHeight(for:))
- The room a card holds, and when it takes its height: `Conduit/Views/Components/ChatCardHeight.swift` (ChatCardHeight, cardStackFrame; ChatRowArrival for pictures, and for the file card or "Couldn't draw" taking a failing card's place), `Conduit/Services/ChatScrollEngine.swift` (cardMeasured, cardFrameChanged, takeCardShifts, cardShiftSettled, scrollRestDelay, cardGrowthDeadline), reached through `Conduit/Views/ChatRowDisclosure.swift` (engine)
- Heights kept across launches: `Conduit/Services/TranscriptPictureMemory.swift` (height, rememberHeight, with the picture sizes), forgotten in `Conduit/Services/AppState.swift` (wipeOfflineChatCache, deleteSavedChats)
- Built from Markdown: `Conduit/Views/Components/MarkdownText.swift` (htmlPreview, math and mermaid blocks)
- Tests: `ConduitTests/ChatScrollEngineTests.swift` (Cards taking their measured height), `ConduitTests/TranscriptInlineImageTests.swift`, `ConduitTests/MarkupBlockTests.swift`, `ConduitTests/MarkdownLargeDocumentTests+HTMLPreview.swift`

**Rulings**
- A card holds one height from its first frame until its page has measured itself: the height it measured on this phone before (kept with the picture sizes; a preview by its file on the connected Hermes, a diagram or formula by kind, text size and source), else a placeholder (280 pt for a preview, 180 for a diagram, 56 for a formula). Loading the file, the page drawing and a redraw (theme, text size, Try again) all happen inside that room (2026-10-25, #1270, #1238).
- A card measured while the reader scrolls (a finger down, or a fling) keeps its room until the scrolling has rested, 0.1 s after the last tick: an offset write would stop a fling, and a finger owns the offset. At rest, a card whose top is above the viewport announces its growth, and the layout pass that lands it moves the offset by the same, inside the pass, so nothing the reader looks at moves; a card on screen grows below what they look at. Following and the hold of a landed page of earlier messages keep the reader still on their own, so those cards take their heights at once; while the page is still loading nothing holds yet, and once its hold has lapsed nothing holds any more, so cards announce as usual then; a growth still waiting when the page lands goes to its hold (2026-10-25, #1270, #1238; a lapsed hold, 2026-10-26). In the background, where the engine leaves the offset alone, a card or picture measured keeps its room until the app is back, and then takes its height the same way (2026-10-26, #1270).
- Outside the chat's scroll engine (job sheets, the saved copy, group rooms) a card takes its height as soon as its page reports, as before, and so does a picture (see Pictures in messages).
- A growth has landed when the card's own frame has changed: a reply streaming in below the reader grows the content too, and never passes for a card above them. The offset moves by the card's own change (for a picture it can differ a little from its estimate), whatever grows or shrinks below the reader in the same pass, at the first report that shows it. The pass can report the card's frame before or after the content size, and nothing tells an end not reported yet from the pass's, so the move goes as far as the content's end as it stands and owes the rest, which the pass's content size lands once it makes the room; the move's own write never relatches following, since that end may be stale. After the pass, a reader the move left within 40 pt of the end follows again, and what no room came for is dropped: rows below shrank under the reader by as much, so the end is as far as anything keeps them, and they follow it. A shrink is bounded by the top alone, and one landing in the same pass takes back what a growth owes. A card that reports again before its growth lands keeps one shift, from its height before the first, so the growth counts once, and a card or picture measured twice while the reader scrolls waits once, with its latest height. A drag, or a jump to the top or to a message, drops a growth still waiting: it was owed to the place the reader left (2026-10-25, #1270; the end as it stands, 2026-10-26).
- A page that fails gives its place the same way: the file card (a preview whose file can't be read or drawn) or "Couldn't draw" (a diagram or formula) waits for the reader's scrolling to rest and, above them, moves the offset by what its layout took, since only its layout knows its height. A preview showing its file card keeps it while the file is read again, and the card comes back the same way once it reads; a surface with no way to read the file shows the file card from the first frame (2026-10-26, #1270).
- When the chat closes, cards and pictures still waiting for a rest take their heights then: one kept with the view (a pushed screen, then back) never waits for a rest that doesn't come. A session switch forgets them, since their rows go with the session (2026-10-25, #1270).

**Open gaps**
- A card never measured on this phone still grows once, at rest; the first scroll up through a chat from another device lands its cards one rest at a time.
- On a cold launch, a card laid out before the kept heights have loaded (read off the main thread as the app opens) holds its placeholder and grows once, at rest, like one never measured. Taking the kept height later would still be a growth, so only a read on the main thread before the first frame would save it.
- A kept height is for the width and text size it was measured at: an iPad whose chat column changed width, or a formula after a text size change, takes the kept height and then its new one, announced like any growth.
- Past 2,000 remembered heights the memo starts again (no LRU), so cards grow once more until each is measured again; the picture sizes have the same limit at 4,000 (see Pictures in messages).
- The saved-chat copy, job sheets and group rooms have no scroll engine, so their cards grow where they are, and above a reader scrolled back move what they read; group rooms draw diagrams and formulas this way, and show no HTML previews (no gateway resolver). Group rooms follow with their own scroll code, so bringing the gate there means moving them onto the chat's engine, a change of its own (see Pictures in messages).

**Checked:** 2026-10-26, #1281 (wipeOfflineChatCache also forgets Predictive's state); at #1270.

## Self-improvement updates

The "💾 Self-improvement review" rows Hermes adds to a chat after it saves a
memory or a skill, and the Chat setting that shows or hides them
(`display.memory_notifications`: Use Hermes default, Always show, Never show).

**Siblings:** the Chat settings row and its caption · the review row in the
chat, live and in the offline copy · chats, project chats, Bot Chat and group
rooms (all the dashboard's chats) · Hermes' messaging platforms · the
notifier's live read of the setting for chats already open

**Code**
- Setting: `Conduit/Views/AuxiliaryViews.swift` (ChatSettingsDetail fields, `display.memory_notifications`), `Conduit/Models/Models.swift` (ProfileDisplayPreferences.showReviews), `Conduit/Services/AppState.swift` (loadProfileDisplayPreferences, setProfileSetting)
- Row: `Conduit/Services/StreamEventParser.swift` (`review.summary`), `Conduit/Services/HermesClient.swift` (reviewActivity), `Conduit/Services/AppState.swift` (the review cache, mergeCachedReviews), `Conduit/Views/ChatView.swift` (SELF-IMPROVEMENT REVIEW, drawnMessageScrollTargets), `Conduit/Views/ChatActivityRows.swift` (ChatMessageScrollTarget.drawsRow, isReview), `Conduit/Views/OfflineChatTranscriptView.swift` (the offline copy)
- Tests: `ConduitTests/AppStateChatResumeTests.swift` (testReviewRowsFollowTheSelfImprovementSetting)
- Notifier: `notifier/review_notices.py`, `notifier/tests/test_review_notices.py`

**Rulings**
- A changed setting reaches chats already open at their next review, with no restart: the dashboard reads it only when it builds a chat's agent, so the plugin reads it again from the chat's profile before each review. Hermes' messaging platforms need nothing, its gateway reads it every turn (2026-10-25, notifier #373, #1260).
- Never show hides the rows a chat already has too, live and in the offline copy (from the setting last read for that profile, kept on the phone, until the dashboard answers; Settings then reads Never show), without deleting them: they come back when the setting does. Anything but "off" (or a YAML false) shows them, as Hermes reads it (2026-10-25, #1260; Eric's rule to close gaps in the same change).

**Open gaps**
- None.

**Checked:** 2026-10-26, #1282 (display settings kept on the phone, so the offline copy follows Never show from launch); 2026-10-25, #1260.

## Profile glow color

The backdrop's warm glow takes a profile's color: the one picked for it in
the Profiles sheet, else the main color of its photo, else its bot's color in
Hermes, else the gold accent.

**Siblings:** the tab roots and the iPad chat placeholder (the profile in
use) · the open chat (chats, project chats, Bot Chat: the chat's own agent)
and its working line · sheets over the open chat (Model, Context) · group
rooms (the profile in use) · Settings and its pages · the Profiles and All
profiles sheets · the Live Activity's color · Settings captions and
model-facing text (none describe the glow)

**Code**
- Colors: `Conduit/Services/ProfileGlowColors.swift`, `Conduit/Services/AppState+V2Shell.swift` (profileGlowTint), `Conduit/Services/AppState.swift` (profileGlowColors, setProfileGlowColor, conversationIdentityProfile), `Conduit/Services/ProfileAppearanceStore.swift` (picks)
- Backdrop: `Conduit/Theme.swift` (ConduitBackdrop), `Conduit/Views/V2/V2TopBar.swift` (V2Backdrop, glowProfile)
- Open chat: `Conduit/Views/V2/V2ConversationScreen.swift`, `Conduit/Views/ChatRowState.swift` (agentGlowTint), `Conduit/Views/ModelPickerView.swift`, `Conduit/Views/AuxiliaryViews.swift` (ContextSheet, SettingsBackdrop)
- Elsewhere: `Conduit/Views/V2/V2SettingsTab.swift`, `Conduit/Views/ProfilePickerSheet.swift`, `Conduit/Views/V2/V2AllProfilesSheet.swift`
- Tests: `ConduitTests/ProfileGlowColorTests.swift`, `ConduitTests/BotModeTests.swift` (conversationIdentityProfile, the bot's glow)

**Rulings**
- A Bot Chat glows in its bot's color: its backdrop, the Model and Context sheets over it, its working line and its Live Activity; the Bots list and every other root keep the profile in use (2026-10-25, Eric's report, #1263).
- Sheets reached from Settings or a page take the glow as an environment value (`settingsGlowTint`), not from AppState, so a sheet built on them needs nothing injected (#638).

**Open gaps**
- The drawer shell (Appearance, V2 off) draws every chat on the gold backdrop, a Bot Chat included, though the Model and Context sheets over it take the chat's glow.
- The chat's other sheets (gateway diagnostics, workspace browser, delegate agents, pinned replies) never took a profile glow and stay gold.

**Checked:** 2026-10-25, #1263.

## Settings rows a toggle reveals

Rows, captions and fields that appear under a Settings switch when it turns
on, and go when it turns off. They slide in and out on the app's motion
curve rather than popping in one frame.

**Siblings:** Calls from Hermes · Location (talking and background layers) ·
Health (detailed readings per category, and sharing turned on from its
consent sheet) · Phone (Reminders read only, attendee email addresses, and
sharing turned on from its consent sheet) · Voice: Enable voice on this device (the setup
checklist and tests), Hands-free on your speech server (its speech server
section), the wake phrase · Live call style's greeting · Sync across devices ·
Cloudflare Access's service token · a connector's Turned on (Capabilities) ·
Predictive (how many, the pause, the first follow-up check) ·
text that describes it (none: no caption or doc mentions the motion) ·
not needed: the live voice modes' Use switches, which Voice never shows (its
mode picker shows a mode's section only once that mode is picked)

**Code**
- Motion: `Conduit/Theme.swift` (ConduitMotion.ease)
- A switch that sets state at once animates its own setter: `Conduit/Views/HermesCallSettingsViews.swift` (change), `Conduit/Views/HealthSettingsViews.swift` (categoryBinding), `Conduit/Views/PhoneSettingsViews.swift` (binding), `Conduit/Views/VoiceSettingsView.swift` (setVoice, localHandsFreeSection, WakePhraseSettingsSection.save), `Conduit/Views/LiveVoiceStyleViews.swift`, `Conduit/Views/AuxiliaryViews.swift` (GatewaySettingsDetail, Cloudflare Access)
- A switch whose state lands later (a consent sheet, the host's answer) animates on the value, page-wide: `Conduit/Views/LocationSettingsViews.swift` (LocationSettingsPage), `Conduit/Views/SyncedPreferencesViews.swift` (also the switch easing back after a failed host check), `Conduit/Views/Capabilities/CapabilityConnectorsTab.swift` (ConnectorDetailPage), `Conduit/Views/PredictiveSettingsView.swift` (PredictiveSettingsPage), `Conduit/Views/HealthSettingsViews.swift` and `Conduit/Views/PhoneSettingsViews.swift` (sharing turned on from the consent sheet)

**Rulings**
- Revealed rows animate with `ConduitMotion.ease`, which is the settle fade under Reduce Motion. Use withAnimation in the setter, or `.animation(_:value:)` on the whole page, never on one section alone: an animation scoped to a section grows its card while the sections below jump (proposed in #1246, 2026-10-25).

**Open gaps**
- A row revealed by something other than a switch (a picker or a host answer) isn't covered here.

**Checked:** 2026-10-26, at #1281 (carrying #1242): Predictive's switches reveal their pickers on the page-wide ease. Earlier 2026-10-25, at #1274: Health and Phone's consent-sheet turn-on animate; the live voice Use switches are not needed (never shown). Earlier at #1246 (fork CI #92): Eric's review added Enable voice and Hands-free; a connector's Turned on and Sync's failed check added from the bot reviews.

## Predictions

Settings > Chat > Predictive: Hermes guesses the user's next move in the
open chat. Suggested replies after a reply, guesses for a paused draft, and
a turn Hermes takes on its own while the chat sits on screen.

**Siblings:** chats, project chats and Bot Chat (one row above the composer) ·
group rooms · the Apple Watch · voice modes and CarPlay · Hermes Desktop and
the TUI on the same chat · the reply push while the chat is on screen · step
summaries' /btw · the composer's draft and Send · the plugin's `/predict`
route, its README section and the CHANGELOG · the Predictive page's captions

**Code**
- Model and store: `Conduit/Services/Predictive.swift` (Predictive, PredictiveStore, PredictiveComposerRequest, PredictiveFollowUpState)
- Asking and the follow-up clock: `Conduit/Services/AppState+Predictive.swift`, fed by `Conduit/Services/AppState+ChatOnScreen.swift` (updateChatOnScreen) and the settled, failed or interrupted turn in `Conduit/Services/AppState.swift`; cleared when the open dashboard signs out, is removed or connects to a different server by forgetPredictiveState in `Conduit/Services/AppState.swift` (wipeOfflineChatCache, prepareChatResumeForConnection; predictiveGeneration drops answers asked before it), and a follow-up's wait by every connect, same server included (prepareChatResumeForConnection, reconnectForRetry, stopWaitingForPredictiveFollowUp); another client's message (noteUserMessageElsewhere) is noted for the wait
- The hidden turn: `Conduit/Services/HermesClient.swift` (sendPrompt, `hidden`; a gateway refusing `display_kind` is remembered and gets no more follow-ups)
- Row and tag: `Conduit/Views/Components/PredictiveRow.swift`, placed in `Conduit/Views/ChatView.swift` (bottomBar, MessageBubble), its reasons in `Conduit/Views/ChatRowState.swift`
- Composer: `Conduit/Views/Components/ComposerBar.swift` (applyPredictiveRequest, predictiveDraftChanged), `Conduit/Views/Components/ComposerUpdates.swift`
- Settings: `Conduit/Views/PredictiveSettingsView.swift`, listed in `Conduit/Views/AuxiliaryViews.swift` (ChatSettingsDetail)
- Notifier, from plugin 0.80: `notifier/predict.py` and `notifier/dashboard/plugin_api.py` (`/predict`), tested in `notifier/tests/test_predict.py`; `notifier/README.md`, `notifier/CHANGELOG.md`
- Tests: `ConduitTests/ChatTypographyTests+Predictive.swift`, the reconnect in `ConduitTests/AppStateChatResumeTests.swift`

**Rulings**
- All three are off by default, device-only, and need the plugin's `predict` capability (0.80+); without it the page says so and nothing is asked (2026-10-25, Michel, #1242).
- Guesses come from the plugin's `POST /predict`, a no-tools fork of the live chat that saves nothing, answered only to the asking device, never from `prompt.btw`, whose answers reach every client and show in Desktop (2026-10-25, Michel, #1242).
- One row of capsules, best first, with no percentages: tap sends, long-press edits; taps in its first 0.4 s are ignored. Continuations are phrase chips, not ghost text (2026-10-25, Michel, #1242).
- Suggested replies are asked once per reply, when it settles on screen or its chat is opened. A draft is asked about after the chosen pause, once per draft, and its answer counts for 4 s; typing folds the row to a ✦ button (2026-10-25, #1242).
- Hermes follows up only while the chat is on screen, settled and unwritten: first check after the chosen wait, then when Hermes asks (held to 30 s–15 min), at most 4 checks per reply, and at most one hidden turn per message the user sends. Conduit measures every duration and sends it (2026-10-25, Michel, #1242).
- On screen means not covered by the sidebar or a room, with Conduit in front. A paused draft's question and a follow-up's hidden turn check it again just before they are sent (2026-10-26, #1281).
- A follow-up's reply holds the chat on screen for pushes even when nobody touched the phone in the last two minutes (2026-10-25, #1242).
- Hide for this chat also stops a follow-up check already asked, and leaving the chat (another chat, the sidebar, a room, Conduit in the background) drops a follow-up's hold and its tag. A tapped guess goes only into the chat it was offered in (2026-10-25, #1242).
- A turn that ends in a system notice, fails or is interrupted tags nothing and doesn't restart the reply's idle time, and a notice merged into the last row is no reply to guess at; a follow-up that never reached Hermes doesn't spend the user's message and is checked again (within the 4 checks), unless the gateway takes no hidden prompts. A follow-up that leaves no reply of its own asks for the reply's guesses again. A switch turned off takes its chips with it (2026-10-26, Eric, #1242).
- Signing out of or removing the open dashboard, or its connection reaching a different server, forgets every guess, the draft they read, hidden follow-ups and checks still waiting, and drops answers still on their way; Delete Saved Chats leaves them, as it leaves the chat in use. A follow-up Hermes queued keeps its tag and hold, since it runs as its own turn, until a reconnect (below), and the turn it waited behind (another client's) gets neither, even when that turn ends before Hermes says the prompt was queued; only one steered or redirected into a running turn loses them (2026-10-26, #1281). When Hermes queued the hidden prompt, a reply to a message someone sent before it (another client's, queued ahead) isn't tagged either, and the chat stays held while Conduit waits: it skips up to 3 such replies, and a fourth ends the wait untagged; a message sent after the hidden prompt runs after it, so once its row is read the next reply is still the follow-up's. A message another client sends during the wait counts even when it's read in before the turn the follow-up waited behind ends, on a gateway that announces `user.message`; without it, only rows read in after that turn count. A turn of a message queued ahead that fails, is interrupted or ends in a notice counts as one of the 3. A reply that ends while a message another client sent hasn't been read into the chat yet, or after the row the follow-up was sent after has left the chat (a reload), isn't tagged and ends the wait, since whose reply it is can't be told. No second follow-up is checked for in a chat while one waits there. A reconnect ends the wait, queued or not, and with it the tag; the hold is no longer renewed and lapses at the next renewal unless someone is using the chat, since the turn may have ended unseen (2026-10-26, Eric, #1290).

**Open gaps**
- Group rooms get no row: with several people and bots, "your next message" is unclear.
- The Apple Watch has no suggested replies yet, where typing is hardest.
- Voice modes and CarPlay get none, by design: calls take turns their own way, and chips while driving distract. With Voice open, no draft is asked about and no follow-up is sent.
- Hide for this chat lasts until Conduit is relaunched; the chat then gets predictions again.
- "Hermes followed up" is kept in memory for this run: after a relaunch or a new copy of the chat from the host, the reply shows without it.
- Step summaries still use `prompt.btw`, so Desktop keeps showing their notes; moving them to `/predict` is left for its own change.
- The fast model is the profile's `auxiliary.conduit_predict` on the host; Conduit can't set it.
- Which reply is Hermes' own, when other clients' messages are queued around the hidden prompt, is inferred from row timestamps (the phone's clock at sending against the host's) and `user.message` events. Hermes sends no turn ownership, so a message sent within clock skew of the prompt, one read into the chat before its event arrives, another device's message repeating the text this iPhone sent last before that message has its row id (taken for this iPhone's own), a message whose event arrives only after the hidden prompt while its turn is the one the prompt queued behind (counted twice), or a message queued ahead whose row is read in before the turn the prompt queued behind ends and whose event came before the prompt (not counted), can still put the tag on the wrong reply; and this iPhone's own message announced back after a newer one of its own is taken for someone else's, which drops the tag. The event's origin isn't read for this (#1290).

**Checked:** 2026-10-26, #1290 (a follow-up's tag skips replies to other messages); at #1281 (carrying #1242).

## Linked Rooms

Group rooms with agents that belong to other people. Each agent runs on its
owner's Hermes, with its owner's model and keys and its owner's rules for the
room, and the hosts reach each other through the rooms mailbox. It's being
built: the notifier side is on its main, and the app side comes in the
`linked-rooms` branch's PRs, so none of it is in the app on main yet.

**Siblings:** the room screen and Group Info in both shells (members from
other installations, their route status and pictures, your agents' choices for
the room) · New Group Chat with linked people, the invite list and the join
card · Settings > People (host setup, Links, Link with someone, Scan and
Paste) · an invite (`conduit://link/`) opened from another app, a chat or the
Camera · the sign-in Scan Code sheet, which Scan reuses · the Chats list
(rooms hosted by others, and deleting one that ended) · the notifier's owner
rules for room turns (tools, the framing, the reply scrub, past-chat search),
with their routes and the `hermes conduit-push rooms` commands · the room
memory guard · the room planner and the room driver's wakeups · a member cut
off by its host · disbanding a room (the home's own agents' hidden chats for
it, and the people linked into it told) and a guest's `rooms forget` · the
rooms mailbox (rooms.milim.dev) · Links
between installations (invites, the four words, unlinking), with their routes
and the `hermes conduit-push links` commands · getting a Hermes ready for
rooms (its API server and the tools rooms may use), with its route and
`hermes conduit-push rooms setup` · the room bridge (a member's Hermes
answering a room's requests over its Link, with When asked and its turns a day
held there, and the home's Hermes reaching a member's agent through it) ·
rooms with people you've linked (a draft and its invites, joining with a grant
for each agent, the start in the running room service, Start now, taking a
draft back, fresh grants while it goes on, leaving it, taking an agent out),
with their routes and the rooms commands `invite`, `drafts`, `start`,
`withdraw`, `invites`, `join`, `decline`, `leave` and `remove` · who's who in
a room (the framing names each other agent's owner and the room's host, and
leaves out agents that are out) · rooms of
only your own agents (unchanged, except that disbanding one now deletes its
hidden chats) · past-chat search in every chat (it no longer finds those
rooms) · approvals for your agents in rooms hosted elsewhere, with their
routes and the rooms commands `approvals`, `approve` and `deny` · copies of
rooms hosted elsewhere (the home's pages to everyone with agents in a room, the
copy each keeps on their own Hermes, its routes and `rooms copies`) · the invite
push (room.invite, on a phone whose Conduit turns it on) and the reply and
failure pushes your agents' turns in rooms hosted elsewhere don't send · a profile
the dashboard didn't start with (new drafts and the setup take
`?conduit_profile=`, as in "Voice on a profile the dashboard didn't start
with") · text that
describes it: the notifier README's "Rooms with other people's agents", "A
member cut off from a room", "Disbanding a room ends its hidden chats",
"Linking with someone", "Setting this Hermes up for rooms", "Rooms with people
you've linked" and "Group rooms between turns", the framing and block
messages models read, Disband's warning, Group Info and the choices page's
captions, Settings captions, the invite's share message

**Code**
- Owner rules: `notifier/room_rules.py` (room_turn, tool_block, framing, scrub, filter_search), `notifier/room_choices.py` (the per-room choices, NEVER), `notifier/__init__.py` (pre_tool_call, pre_llm_call, transform_llm_output, transform_tool_result), `notifier/dashboard/plugin_api.py` (/rooms/choices, /rooms/defaults, capability room-rules), `notifier/cli.py` (rooms show, rooms set), `notifier/README.md` (Rooms with other people's agents)
- Memory guard, planner and wakeups: `notifier/room_memory.py`, `notifier/room_planner.py`, `notifier/room_wakeups.py` (a room's pass that ends doesn't keep every room's pass going), `notifier/README.md` (Group rooms between turns)
- Cut-off members and disband cleanup: `notifier/room_cutoff.py` (MemberCutOff, read before Hermes sets a turn up), `notifier/room_cleanup.py` (the disband guard, which first tells the people linked into a room, the load sweep, forget_room), `notifier/dashboard/plugin_api.py` (DELETE /rooms/sessions, capability room-forget; it installs both guards where the dashboard drives rooms), `notifier/cli.py` (rooms forget), `notifier/README.md` (A member cut off from a room, Disbanding a room ends its hidden chats)
- Mailbox: `notifier/mailbox/src/server.mjs`, `notifier/mailbox/README.md` (protocol v1, self-hosting), `notifier/mailbox/deploy/compose.yaml`
- Links: `notifier/room_links.py` (invites, the accept and its confirm, unlinking, the inbox loop, links.json), `notifier/room_identity.py` (an installation's keys and its four words), `notifier/bip39_english.txt`, `notifier/room_envelope.py` (sealed, signed envelopes), `notifier/room_mailbox.py` (the mailbox client, which looks a peer mailbox's name up), `notifier/dashboard/plugin_api.py` (/rooms/identity, /rooms/links, capability room-links), `notifier/cli.py` (links invite, preview, accept, list, remove, cancel), `notifier/README.md` (Linking with someone)
- Host setup: `notifier/room_setup.py` (what a profile needs, the setup and its gateway restart), `notifier/dashboard/plugin_api.py` (/rooms/setup, capability room-setup; `?conduit_profile=` with capability room-dashboard-profiles, and no restart from a plugin host), `notifier/cli.py` (rooms setup), `notifier/README.md` (Setting this Hermes up for rooms)
- Room bridge, a member's side: `notifier/room_bridge.py` (the envelopes' bodies and their checks, a grant's scope, bridge.json), `notifier/room_bridge_member.py` (a member's Hermes answers a home's room requests over its Link: the replay to its own API server, When asked and turns a day as "(pass)" runs, the run's statuses, the 10-minute cap), `notifier/room_links.py` (`Received.age` and `root`), `notifier/room_mailbox.py` (`Delivered.age`, by the mailbox's clock), `notifier/dashboard/plugin_api.py` (starts the bridge before the links loop)
- Room bridge, the home's side: `notifier/room_bridge_home.py` (the loopback server Hermes reaches a member's agent at: each request carried over the Link, status reads answered from the statuses the member sends, a quiet member, a 12-minute turn and an unanswered dispatch read failed, Stop and revoke through an outbox, bridge.json's home section), `notifier/room_bridge.py` (the route table, the run states and the fields Hermes' client reads, `url`, `start` for both sides)
- Rooms over Links: `notifier/room_invites.py` (drafts and invites on both sides, the answers, the rooms loop beside the bridge, rooms.json and its outbox, the join card's choices from the last room with the same people, who's who with each member's status; while a room goes on, the fresh grants every 12 hours, leaving, taking an agent out and the end of a disbanded room, with their envelopes), `notifier/room_join.py` (a join's grants for its places, never approve, the reservation, the catalog from this Hermes' API server, the bridge binding and the choices, and undoing them; `renew`), `notifier/room_start.py` (the start: each agent probed through the bridge, the room made in the running room service the draft names, legacy or canonical, its routes registered live, and the gateway's lock on the CLI's drafts; later a route's fresh grant, `swap`, and a member cut off, `cut_off` and `revoke`), `notifier/room_bridge.py` (`grant_issued_at`), `notifier/room_choices.py` (a room's people, `last_with`), `notifier/room_rules.py` and `notifier/__init__.py` (the framing names other agents' owners and the room's host, and leaves out agents that are out), `notifier/dashboard/plugin_api.py` (/rooms/drafts, /rooms/drafts/start, /rooms/invites, /rooms/invites/answer, /rooms/people, capability room-invites; a new draft's `?conduit_profile=`, capability room-dashboard-profiles; /rooms/leave, /rooms/drafts/remove, capability room-leave; the rooms loop starts with the bridge), `notifier/cli.py` (rooms invite, drafts, start, withdraw, invites, join, decline, leave, remove), `notifier/README.md` (Rooms with people you've linked)
- Copies of rooms hosted elsewhere: `notifier/room_copies.py` (the home's pages, one waiting for its answer at a time; the copy, kept with Hermes' replica store in conduit-rooms/copies.db; what Conduit reads), `notifier/room_invites.py` (room.page and room.copied, the rooms loop's pass), `notifier/dashboard/plugin_api.py` (/rooms/copies, /rooms/copies/log, capability room-copies), `notifier/cli.py` (rooms copies), `notifier/README.md` (Rooms with people you've linked)
- Approvals from rooms hosted elsewhere: `notifier/room_approvals.py` (each approval your agents' turns there wait for, read with the run's own grant; the answer, once or deny, through this Hermes' API server with a grant for that answer alone; the session its notification names), `notifier/dashboard/plugin_api.py` (/rooms/approvals, /rooms/approvals/answer, capability room-approvals), `notifier/cli.py` (rooms approvals, approve, deny), `notifier/README.md` (Rooms with people you've linked)
- The invite push and quiet room turns: `notifier/room_invites.py` (notify_invite, Rooms' notify), `notifier/events.py` (sanitize_room), `notifier/e2e.py` (the room sealed, its ids alone when it can't be), `notifier/client.py` (relay_takes), `notifier/relay/src/server.mjs` (validateRoom, genericCopy, shouldDeliver, the gateway's GET /v1/meta, capability room-invites), `notifier/relay/src/store.mjs` (room_invite, off by default), `notifier/__init__.py` (_member_room_turn), `notifier/README.md` (Rooms with people you've linked), `notifier/docs/privacy/index.html` (room invites); tests `notifier/tests/test_delivery.py`, `notifier/tests/test_turn_end_pushes.py`, `notifier/relay/test/server.test.mjs`, `notifier/relay/test/decisions.e2e.test.mjs`
- App, today's rooms (a member from another installation has target kind peer): `Conduit/Services/GroupChatModels.swift` (GroupMember.target, members(namedBy:)), `Conduit/Services/AppState.swift` (activeRoomResponder, groupMemberBot), `Conduit/Views/GroupChatView.swift` (and Disband's warning), `Conduit/Views/V2/V2ConversationScreen.swift` (Disband's warning in V2), `Conduit/Services/HermesClient.swift` (groups.*)
- App, on the `linked-rooms` branch only, so not in backticks: Conduit/Services/RoomChoices.swift (RoomChoices, RoomChoicesClient, canSetRoomChoices), Conduit/Views/GroupRoomInfoView.swift (GroupRoomInfoSheet, RoomAgentChoicesView), ConduitTests/GroupChatModelsTests+LinkedRooms.swift; in the files above, GroupPeerRoute, GroupMemberActivity, responderState, liveMember, rosterBot and GroupRoomDisband (GroupChatModels.swift), roomResponderCache and activeRoomResponderState (AppState.swift), and Group Info in both room menus. Each of the branch's PRs names here the app paths it adds
- Settings > People, on the branch only too: Conduit/Views/PeopleSettingsViews.swift (PeopleSettingsPage, RoomSetupSection, PeopleSettingsText; Link with someone, Scan, Paste), Conduit/Views/RoomLinkSheets.swift (RoomLinkInviteSheet, RoomLinkOpenedSheet, RoomLinkQRCode, RoomLinkSheetText), Conduit/Services/RoomLinks.swift (RoomLinksClient, RoomLinkURL, canLinkRooms, routeRoomLink), Conduit/Services/RoomSetup.swift (RoomSetupClient, canSetUpRooms), ConduitTests/GroupChatModelsTests+People.swift; in files on main, the People row under Hermes in both shells (`Conduit/Views/AuxiliaryViews.swift`), DashboardTicketBridgeError.meaningfulDetail (`Conduit/Services/DashboardTicketBridge.swift`), pendingRoomLink (`Conduit/Services/AppState.swift`), an invite's way in through openURL and onOpenURL (`Conduit/ConduitApp.swift`) to its sheet (`Conduit/Views/RootView.swift`), the scheme's notes (`Conduit/Services/ConduitAppLink.swift`), and CodeScanPurpose, the scanner's words for an invite (`Conduit/Views/Login/DashboardCodeScanner.swift`)
- Tests: `notifier/tests/test_room_rules.py`, `notifier/tests/test_room_choices.py`, `notifier/tests/test_room_memory.py`, `notifier/tests/test_room_cutoff.py`, `notifier/tests/test_room_cleanup.py`, `notifier/tests/test_room_identity.py`, `notifier/tests/test_room_envelope.py`, `notifier/tests/test_room_mailbox.py`, `notifier/tests/test_room_links.py`, `notifier/tests/test_room_wakeups.py`, `notifier/tests/test_room_setup.py`, `notifier/tests/test_room_bridge.py`, `notifier/tests/test_room_bridge_member.py`, `notifier/tests/test_room_bridge_home.py`, `notifier/tests/test_room_invites.py`, `notifier/tests/test_room_join.py`, `notifier/tests/test_room_start.py`, `notifier/tests/test_room_approvals.py`, `notifier/tests/test_room_copies.py`, `notifier/tests/roomlink_client.py` (Hermes' own RoomLink client, verbatim from c73cbcc4), `notifier/mailbox/test/server.e2e.test.mjs`

**Rulings**
- The app side stays off main: Linked Rooms PRs target `linked-rooms`, which reaches main only once Eric has seen it all work, like `pulse`. The notifier side is on its main, hidden until Conduit shows it (2026-10-23, Eric).
- Main reaches `linked-rooms` by a merge commit, never a squash, as it reaches `pulse`, so the next merge of main doesn't re-stitch old conflicts (2026-10-26, #1287; Pulse's ruling from #1186).
- Memory stays on in rooms. Instead, past-chat search is off unless chosen, nothing from a room turn is saved to memory, skills or a memory provider, the agent is told who's asking, and what it shares follows its owner's choice for the room. A provider's automatic recall stays on, like MEMORY.md (2026-10-22, Eric; notifier #305).
- Each owner's rules run on their own host, whichever host the room lives on. A room's choices default to Talk only, ask first, no past-chat search, joins in and 40 turns a day. Memory and skill writes, delegation, messaging, scheduled jobs, running code and Conduit's calls and settings are never allowed, the background review's included (2026-10-25, notifier #379).
- The rules hold through Hermes' tool hooks, which see a call only when it carries the room session's id. A tool that calls other tools without it (`execute_code`) is never allowed, and a profile whose tools run outside the hooks (the Codex app-server runtime) can't take part in a room with other people's agents (2026-10-25, notifier #379).
- A room whose store or choices can't be read, or aren't of a shape Hermes or the plugin writes, or a room session Hermes hasn't titled yet, gets no tools that turn; a room's broken choices get Talk only, never the defaults. A session store that can't be read blocks each tool call it can't check, in any chat, until it can be read; a turn on Hermes' room platform still gets the framing and the scrub. A room in no store runs as Hermes alone would (its tools and its search hits), with a warning in the log, and a disbanded room keeps its rules (2026-10-26, notifier #379). So does a turn where the plugin can't find the Hermes home, since blocking there would block every chat, but a past-chat search there fails when it names rooms (2026-10-26, notifier #384).
- The rules follow a room's sessions: a compaction's continuation (Hermes moves the title to it) and a delegated child keep the room, whatever title Hermes gives the child, and the memory guard follows them the same way; a branch is its own conversation; past-chat search checks every hit, whatever source Hermes gives it. Tool Search's bridge works whenever anything is allowed, since Hermes runs the hooks on the tool it reaches, and a `tool_call` the hooks see whole is checked by every tool it names (2026-10-26, notifier #379).
- Rooms of only your own agents get none of the rules: they apply once a room seats a member from another installation (2026-10-25, notifier #379). Disbanding one deletes its hidden chats, as in every room (2026-10-26, Eric; notifier #384).
- A member whose host refuses the room (its grant revoked or run out) fails its turn once, with a reason, and the room goes on without it. It stays out until its link is saved again, with no probe, so renewing a link saves it through Hermes. A member that's only offline is Hermes' to retry (2026-10-26, notifier #384).
- Disbanding a room deletes the home's own agents' hidden chats for it, with their earlier history and their helpers' chats, in every room, rooms of only your own agents too. Agents on other people's Hermes keep theirs, and their owners delete them later with `hermes conduit-push rooms forget` or the route the Chats list calls, which refuses a room still going on that host (2026-10-26, Eric; notifier #384).
- Every link goes through the mailbox, on one LAN too. The shared one is rooms.milim.dev, a service of its own beside push.milim.dev (2026-10-22, Eric).
- An agent runs on its owner's host with its owner's model and keys, so each owner pays for their own (2026-10-22, Eric).
- Links are an installation's, not a profile's: each Hermes home has one identity, whose four words the other person compares, and the links routes take no profile. An invite (a link, or its QR code) is good for one accept within 24 hours. The inviter's Hermes confirms it, and the acceptor's then uses the mailbox that signed confirm names, not the invite's. Unlinking ends a Link at once on that side, and on the other when it next reads its mailbox. A Hermes keeps up to 50 Links and 10 waiting invites, each invite holding a place for its Link (2026-10-26, notifier #390). A peer's mailbox named by a host name is looked up before anything is sent to it, and refused (`bad_url`) when any address it has is on this computer or a private network (2026-10-26, notifier #397).
- Getting a Hermes ready for rooms is one setup, from `hermes conduit-push rooms setup` or the route Settings > People calls, for one profile. It turns on the installation's API server (with a key made on the host that never leaves it, and a named profile's own key), saves the profile's room ceiling exactly, with MCP servers and toolsets added later kept out until they're added there, turns approvals that are off to manual, and restarts the gateway only when the API server isn't running. What it can't fix (YOLO mode, a managed install, a profile the host gateway doesn't serve, no free port) stops it before anything is written. A room pins its members' ceilings when it starts, so a changed ceiling stops that agent answering in rooms already started, and changing one the setup saved says so before it saves (2026-10-26, notifier #398). For a profile the dashboard didn't start with, on Hermes 0.22.3 and later, the route takes `?conduit_profile=`; one served in that profile's plugin host saves but doesn't restart the gateway, and says to restart it (2026-10-27, notifier #419).
- A member's Hermes answers a room's requests only over the Link its grant's scope is bound to (bound when the agent joins), for that grant's profile, replayed to its own API server with the grant, never through a proxy. Approvals and clarify are refused there: the agent's owner answers them on their own Hermes. A request that waited more than 30 s at the mailbox, by the mailbox's clock, is dropped, since the home asks again if it still needs to, so a Hermes that was off never runs the turns it missed; stops and revokes apply however old. When asked and Listens only answer with a "(pass)" run and no model call; past its turns a day, the day's first turn is a notice and the rest pass. A turn still running 10 minutes after it started is stopped. Only a run's status and its final reply (cut to 64 KiB) go back, and a refusal as its code with a fixed sentence, never Hermes' text (2026-10-27, notifier #401).
- A home's Hermes reaches a member's agent through the bridge's loopback server, at the URL the agent's route names (`room_bridge.url`: its Link and profile), only with a HermesRoom grant and only over that Link. Hermes' API key never leaves the host, approvals and clarify are refused there with nothing sent, and a Link that ended reads cut off. The member's answer is waited for 15 s: no answer is 504, and the mailbox refusing a request, 16 waiting or 60 a minute on a Link are 503, never a 4xx, which Hermes takes as a turn not admitted. Status reads are answered there from the statuses the member sends. A member quiet for 3 minutes, a turn still running 12 minutes after its admission, and a dispatch the member never answered, at Hermes' recovery of it, read failed with a sentence naming the Link ("Laifu's Hermes didn't answer."), so the room goes on. A read, a stop or a kept admission is answered there only for a grant the member took for that run; anything else is asked of the member (2026-10-27, notifier #406).
- A room with people you've linked starts as a draft on its home, the Hermes that will host it: its name, the creator's own agents, and up to 5 people by Link, with up to 6 agents in all. Each Link gets (6 − the creator's agents) ÷ Links places, so no answer can overflow the room. It starts by itself once everyone has answered, or with whoever has joined when its creator starts it anyway (Start now); with fewer than 2 agents it makes no room and ends `too_few`. A draft lasts 7 days, the mailbox's hold, and can be taken back while it waits, which undoes the joins on each person's Hermes (2026-10-27, notifier #409).
- An invite's join card shows who it's from (the Link's name), the room's name, the other people and agents, the places, and each profile's choices for the room from its most recent room with the same people (the same Links and other people's names), else its defaults. Joining mints each agent a grant on its own Hermes for its place: dispatch for 24 hours, status and stop for 30 days, never approve. Hermes reserves the place, the catalog comes from that Hermes' own API server with the new grant (the grant names the policy the API server runs, which a look-only grant for a minute reads first, and an API server that doesn't answer, or whose policy changes while it joins, refuses the join, `api_server`), the bridge binds the grant to the Link, and the agent's choices are saved. A join is refused with nothing made or sent for a profile not set up for rooms, one whose turns run on Codex's app server, an invite that ran out, a Link that ended, or more agents than places; one agent failing undoes the others, and so does the home's word on the room, or the invite running out, while they join (`ended`, `lapsed`) (2026-10-27, notifier #409).
- The home takes an answer only from the Link it invited, for that Link's places, from the installation that Link's answers first came from, while the draft waits. At the start it asks each joined agent's Hermes through the bridge whether it still takes the grant: a refusal (a 4xx but 408 and 429) or a changed catalog or scope leaves the agent out, and no answer keeps it, for the bridge to settle its turns. The room is made in the running room service with every member at once, and each linked agent's route is registered at the bridge's URL, live with no restart on either side; a route that can't be saved leaves its agent cut off, and a create that fails is tried on 3 passes, then ends `start_failed`. Each person's Hermes hears that it started, with who's in it, or why not (`started_without_you`, `refused`, `withdrawn`, `lapsed`, `too_few`, `start_failed`) (2026-10-27, notifier #409).
- The room goes in the room service the request that made it would use: with the dashboard in the gateway, that profile's canonical service, owned by the request's subject as Conduit's own rooms there are; else the legacy one the dashboard runs. A draft from the CLI goes to the gateway's while the gateway's dashboard runs the rooms loop, even with another dashboard beside it (Hermes Desktop's), else to the dashboard's. Answers arrive, and rooms start, only in a dashboard's rooms loop, one start at a time per installation (2026-10-27, notifier #409). A draft for a profile the dashboard didn't start with comes with `?conduit_profile=` (capability room-dashboard-profiles), so it's made in the dashboard for that profile's service; made with `?profile=`, it's made in the profile's plugin host and starts in the legacy service, not refused, since the plugin can't tell that host from a Hermes that runs every plugin in a host beside a legacy dashboard (2026-10-27, notifier #419).
- A linked agent's peer id is `l` and 12 hex of its Link id's SHA-256, and its member id that and `-<n>`, since Hermes' ids don't take a Link id's base64url. Its handle comes from its owner, made unique in the room (`laifu`, then `laifu-2`), with `@user`, `@all` and `@everyone` reserved; an agent named in the CLI gets its handle and name as Conduit tags its bot, and the default profile with no bot name is `@hermes`, Hermes. Every host's framing names each other agent's owner and the room's host, by the names this host's owner gave their Links, and GET /rooms/people gives that record for the app (2026-10-27, notifier #409). The record gives each member's status (in, left, removed), and the home's framing stops naming agents that are out, which Hermes' roster keeps; on a member's Hermes only its own agents' status is known. The CLI's drafts show a started room's agents by their handles there, which `rooms remove` takes (2026-10-27, notifier #411).
- The home's own agents need no room setup (they run in its own room service, with no grant) and always join in: their How it takes part and Turns a day aren't enforced there, as the build plan's decision 8 has it for v1 (2026-10-27, notifier #409).
- Both sides keep their drafts, invites and outbox in conduit-rooms/rooms.json in the root Hermes home, 0600 under a file lock, and each envelope has its own message id, so one sent twice lands once. Grants travel only in answers, fresh grants' envelopes (notifier #411) and that file, never in a route's answer, the CLI's output or a log line. A join whose room never starts is undone a week after its invite ran out, and ended drafts and invites are forgotten after 30 days. The routes (capability room-invites) answer 60 requests a minute between them, and one that sends over the Links answers within 50 s or with `timed_out` (504) (2026-10-27, notifier #409).
- While a room goes on, each joined agent's own Hermes mints it a fresh grant every 12 hours, from its join until it's out of the room, so a waiting join's too: the same place and policy, a new grant id, 24 hours to start turns and 30 days to read and stop them from then. The home takes it only from the agent's own Link, for its own place, while the agent is in the room, and only when it was issued after the one the home has, and puts it in the agent's route in the room service the room started in (`register_peer_route` again, which saves before it publishes); a route cut off at the start gets saved then, and one the room service dropped itself (a disband's) isn't brought back. Renewing never revokes anything, since Hermes revokes a grant's whole scope. A renewal its API server doesn't answer is tried again in a minute, one for a changed policy or a Hermes missing a call in 12 hours, and a refusal, a grant past its 30 days or a Link that ended stops that agent's renewals, so its turns read cut off once its grant runs out (2026-10-27, notifier #411).
- A person takes some or all of their agents out of a started room (POST /rooms/leave, `rooms leave`): each is undone on their own Hermes at once (unbound, its grant's scope revoked) and the home cuts off its route, so its queued turns fail as a cut-off member's do. A room that hasn't started can't be left (`not_started`): while its invite waits it can be declined (`rooms decline`), and once joined it can be left when the room starts. Their hidden chats for the room stay, for `rooms forget` (Eric, 2026-10-26) (2026-10-27, notifier #411).
- The home takes a linked person's agent out of a started room (POST /rooms/drafts/remove, by member id or handle, `rooms remove`): it revokes the agent's grant on its Hermes through the route, where that answers, cuts off the route, and tells its Hermes, which undoes the join. The home's own agents can't be taken out, since a room in Hermes keeps its members: disbanding ends it (2026-10-27, notifier #411).
- Disbanding a room over Links ends it on the home and tells each person with agents still in it, whose Hermes undo their joins, so a revoke Hermes' disband sent through the bridge and lost still ends it there; their hidden chats stay (2026-10-27, notifier #411).
- An approval one of your agents' turns waits for in a room hosted elsewhere waits on your own Hermes, and the home only hears that the turn waits. GET /rooms/approvals lists each, the oldest turn's first, with the room, who hosts it, the agent by its handle there and what it asks, reading each run with the grant the bridge keeps for it, since Hermes ties a room's run to the grant scope that started it. POST /rooms/approvals/answer (`rooms approve`, `rooms deny`) answers it once or deny only, through this Hermes' own API server, with a grant made for that answer alone: the run's scope and policy, approve only, for a minute, never stored, sent, logged or returned, and not revoked, which would revoke the agent's own. Each listed approval names the session its "Approval needed" notification names (`session_key`), for the app to match them. The routes (capability room-approvals) take no profile and answer 60 requests a minute of their own, on two threads of their own, each within 30 s, so a slow API server never holds the dashboard's shared ones (2026-10-27, notifier #416).
- An invite tells the invited person's phone: their Hermes sends a room.invite push when it comes in, once per invite, with the pairing of the profile its dashboard runs as, titled "<who> invited you to <room>" and carrying the invite's Link and room for the tap. The relay sends it only to a phone whose Conduit turned its `room_invite` preference on, off until then, so main's app, which would show it as a reply, gets none; see Notifications for the gate on relays from before it and what stays sealed. An invite dropped as it comes in (over the 50 kept) tells no one, and a push that fails never stops the rooms loop (2026-10-27, #1381, notifier #425).
- Everyone whose agents are in a room keeps a copy of it on their own Hermes, which their Conduit reads, never the home. The home sends each of them its log a page at a time (room.page: at most 500 events and 160 KB, one waiting for its answer at a time and sent again after a minute without one), with what the room is doing (whether it ended, who's answering, each linked agent's route), never the home's approvals or its own agents' turn errors. Their Hermes takes a page only over the Link that invited it, once the room started, from the room's own authority, keeps it with Hermes' replica store in its own conduit-rooms/copies.db (owner only, apart from Hermes' rooms), and answers with what the copy holds (room.copied), so a gap or a lost page starts the next one where the copy is. Pages stop when a person's agents are all out; a disbanded room's go on until every copy has its end. GET /rooms/copies, /rooms/copies/log and DELETE /rooms/copies (capability room-copies, `rooms copies`) read and forget them (2026-10-28, notifier #434).
- Your agents' turns in a room someone else hosts send no reply or failure push and no automatic alert call, since the room shows them and their hidden chats aren't ones Conduit opens; approvals and questions still notify. A turn whose room can't be told from the session store notifies as any other (2026-10-27, #1381, notifier #425).
- Who's live in a room: the gateway's live turns where it reports them (`member_activity`, Hermes c73cbcc4), a running or stopping turn before a queued one, as Hermes Desktop reads them, and a status this build doesn't know is skipped; else the log, as before. A live member on another Hermes whose route says its Hermes refused the room reads "<name> is cut off", and one whose Hermes couldn't be reached reads "<name> can't be reached", in the header and where its reply would land, until its turn runs, whether the turn names it by member id or, having none, by profile. Hermes keeps routes in memory, so one not tried since its room service started reads as responding (2026-10-26, #1289).
- Disband's warning in a room with a member from another installation says the room ends for everyone, your agents' sessions for it are deleted, and agents on other people's Hermes keep theirs. Rooms of only your own agents keep the old text, which holds since notifier #384 (2026-10-26, #1289).
- Group Info, from the room menu in both shells, lists each member as your agent or on another Hermes, with its route's trouble. In a room with a member from another installation, each of your agents opens its choices for the room when the plugin reports room-rules, which stays out of usedCapabilities, so an older plugin gets no update notice. The choices page offers Talk only and Look things up, and shows Use my data or Custom, with its tools, only while one is the choice; how an agent takes part and its turns a day stay off it until rooms go over Links (N5), where the room bridge holds agents to them. Each change sends only that choice, one at a time from the tap, so an older answer can't land over a newer change; the page shows what the plugin answers, refuses an answer that isn't ok or names another room, and requests stay with the dashboard they were made for. The note's footer says it holds up to 1,000 characters, where typing stops (2026-10-26, #1289).
- A member on another Hermes never takes one of your bots' names, pictures or colors, whatever its profile is called there (2026-10-26, #1289).
- Settings > People is one page, from a People row under Hermes in both shells, shown while the plugin reports room-links. Its host setup needs room-setup, and with an older plugin the page says to update it. Neither joins usedCapabilities, so an older plugin gets no update notice. The Links part takes no profile; host setup is for the profile in use, which it names. Requests stay with the dashboard they were made for, and an unlink or a cancel, which waits on the mailbox, gets 55 s, past the plugin's 50. A refusal shows the plugin's words, a 502, 503 or 504 with words of its own too, since those are the mailbox's answers, not a dashboard that couldn't reach Hermes (2026-10-26, #1323).
- Host setup lists what Set up will do, from what the plugin says it would change, or what blocks it, with only Check again then. The tools rooms may use are a switch for each toolset the plugin offers, starting from what it saved, and a setup that leaves them as they were keeps that ceiling as it is. Changing a ceiling the setup saved, from Change or from Set up, asks first with the CLI's words: the agent then stops answering in rooms already started with other people's agents. While the API server is already on, the page says other apps using it get only these tools too. A gateway busy with chats asks before restarting (Restart now or Later), and a restart that starts is followed every 2 s for up to 30 s, until the API server runs or says why it doesn't (2026-10-26, #1323).
- Each Link shows its name, its status (Linked; waiting for the other Hermes to confirm; or never confirmed, so ask for a new invite; none for a status this build doesn't know) and their four words, with Unlink, which asks first and says it unlinks both sides. While one waits, the page reads the list every 5 s for up to 3 minutes. An invite waiting shows the name it shows you by and until when, with Cancel invite. Your Hermes' words show once its first invite or accept made its keys, and a Hermes without Python's cryptography package says it can't make Links. While there's a Link or an invite and nothing on the host reads the mailbox, the page says what the other side sends waits there, for up to 7 days (2026-10-26, #1323).
- Only the plugin reads an invite. The app takes `conduit://link/` and a base64url payload, 2,048 characters in all at most, as the plugin does, whatever the case of the scheme and host, and sends it in the plugin's spelling. It never logs one and leaves it out of descriptions, since its token links whoever holds it with the inviter (2026-10-26, #1327).
- Link with someone, at the top of Settings > People, asks for the name the other person sees, kept on this device for the next invite or accept, then makes the invite and shows its QR code, Send the invite (the share sheet, with the link), your Hermes' four words to compare, and until when it works, for one person. While it shows, it reads the Links every 3 s for up to 3 minutes and says when they've linked. Making and accepting an invite wait on the mailbox, so they get 55 s; reading one keeps the bridge's own time (2026-10-26, #1327).
- An invite opened from another app (the share link, or the Camera reading its QR code), tapped in a chat, scanned with Scan or pasted opens one sheet over the app, and nothing else reads it: no chat or Settings link, no sign-in code. One the app can't read opens nothing. The sheet shows who it's from, their Hermes' four words to check with them, the mailbox's host, until when it works and, with more than one dashboard saved, which Hermes links; then Link with <name> (the catalog's Link is a web link), with the name they'll see you by. It stops there when the invite is your own, ran out, or is from someone already linked, whose Link it names, in that order. Until Conduit has connected and the plugin says what it serves, it waits, and a plugin without room-links says to update it (2026-10-26, #1327).
- After Link with <name>, the sheet shows the Link waiting and reads the list every 3 s for up to 90 s, until it's linked. One still waiting then says their Hermes confirms once it reads its mailbox, and one gone from the list says to ask for a new invite. An accept the mailbox couldn't take yet keeps its Link waiting: the sheet shows the plugin's words and follows that Link. An invite from someone whose Link still waits opens on that Link (2026-10-26, #1327).
- Scan reuses the sign-in Scan Code sheet, with an invite's words and without the prompt that asks Hermes for a sign-in code, and the invite opens once the scanner has closed. Paste is the system's paste control, so iOS asks nothing before it reads the clipboard, and it takes the first invite in what was copied (2026-10-26, #1327).

**Open gaps**
- On main the app shows none of it, and invites are made and opened with `hermes conduit-push links`. The `linked-rooms` branch has the room screen, Group Info with your agents' choices, and Settings > People with host setup, the Links and linking with someone; New Group Chat with linked people, the join card and the Chats list come in its later PRs, with their Settings captions. Until then a room with linked people is made with `hermes conduit-push rooms invite` and joined with `rooms join`, and choices for a room hosted elsewhere are set with `hermes conduit-push rooms set`.
- How an agent takes part and its turns a day are held by the room bridge (notifier #401 and #406), for agents in rooms hosted elsewhere; the home's own agents always join in. The choices page leaves them out until C3, which shows them only for agents in rooms hosted elsewhere.
- Other people's leaving isn't told to a room's other hosts: on a member's Hermes, who's who knows only its own agents' status, while the home's knows everyone's.
- Leaving a room, taking an agent out and who's out are in the notifier and its CLI only: C4 adds Leave to a room hosted by others, Take out to Group Info in your own, and who left or was taken out.
- Use my data has no room-safe data tools yet (free/busy comes first).
- A memory provider's automatic recall can't be skipped in a room without a Hermes change (written up for Hermes).
- On main, Disband's warning says every member's session ends, which holds for rooms of your own agents; the `linked-rooms` branch's says that in a room with other people's agents theirs stay on their hosts.
- On main a cut-off member shows only as a failed turn (reason code unknown: Hermes has none for it); the `linked-rooms` branch's room screen reads its route status. Deleting an ended room hosted elsewhere from the Chats list comes with the branch's Chats list.
- The branch's host setup sends `?profile=`, so for a profile the dashboard didn't start with it saves without restarting the gateway and says to restart it. C3 sends `?conduit_profile=` to the setup and to new drafts when the plugin lists room-dashboard-profiles.
- Approvals for your agents in rooms hosted elsewhere are answered on your own Hermes with `hermes conduit-push rooms approvals`, `approve` and `deny`, or by a call from Hermes about one; C3 adds their card to the app, opened from the "Approval needed" notification by its `session_key`.
- No app turns the relay's `room_invite` on yet, so an invite shows only in `hermes conduit-push rooms invites`: C3c, on the `linked-rooms` branch, turns it on with the invite push's copy, its tap to the join card and Settings > Notifications' Room invites.
- No app reads the copies of rooms hosted elsewhere yet: C4, on the `linked-rooms` branch, shows those rooms in the Chats list and the room screen from them, and forgets one with its hidden chats when you delete it.
- A copy's events are Hermes' as the home logged them, apart from the home's own agents' turn errors; a single event too big for a page (160 KB) reaches the copy without its payload.
- Agents that aren't Hermes (an A2A member) are left out.
- An acceptor's Hermes that stays off for more than 7 days while its confirm waits at the mailbox leaves the inviter's side linked until its owner unlinks it (the notifier README says so).
- Changing the tools rooms may use says the agent stops answering in rooms already started, but not in which.
- An invite opened from another app while a sheet is already up (classic Settings, say) can't show over it, as a sign-in code link can't: open it again once the sheet is closed.

**Checked:** 2026-10-28, #1410 (copies of rooms hosted elsewhere), with notifier #434; 2026-10-27, #1381 (the invite push and quiet room turns), with notifier #425; #1360 (new drafts and the setup on a profile the dashboard didn't start with), with notifier #387, #390, #396, #397, #398, #401, #406, #409, #411, #416 and #419.

## Kanban workers' transcripts

A Kanban task's worker runs in a Hermes session of its own (source
`kanban`). Hermes refuses to reopen one as a chat (`session.resume` 4132):
only the board may run it, so it can supervise the worker. Conduit leaves
these sessions out wherever it offers chats, and the task's Worker Log is
where to follow one.

**Siblings:** each profile's chats list and its archived list (and their
`session.list` fallback) · All profiles · project chats (lanes and
previews) · search "In messages" · find chat on a phone call in Gemini,
Qwen, Grok, GPT-Live and Local Live (VoiceChatFinder) · Classic voice and
Hermes-run turns, which search with Hermes' own `session_search` · find chat
on an Apple Watch call (notifier) · CarPlay's chat list, the Home Screen
launcher widget's conversation picker, the Share extension's chat picker and
the home voice button's Recent menu (they read the same list, the pickers
through the widget snapshot) · opening a chat from a
link or notification (the message shown) · the Kanban task's Worker Log ·
Hermes Desktop's sidebar (upstream, leaves `kanban` out too)

**Code**
- Sources: `Conduit/Models/Models.swift` (SessionSource.hermesKanbanSource, chatListExcludedSources)
- Lists: `Conduit/Services/AppState.swift` (profileSessionsPath, archivedSessionsPath), `Conduit/Models/AllProfilesChats.swift` (sessionsPath), `Conduit/Services/HermesClient.swift` (MessageNormalizer.normalizeSessions drops `kanban` rows from every list it builds: the `session.list` fallback, project lanes and previews)
- Search: `Conduit/Services/SessionContentSearch.swift` (path), `Conduit/Voice/VoiceChatFinder.swift` (path), `notifier/dashboard/plugin_api.py` (run_watch_find_chat, CHAT_SEARCH_EXCLUDED_SOURCES)
- Opening one anyway: `Conduit/Services/AppState.swift` (the 4132 case where a resume fails, reconciliationWasKanbanWorker)
- Pickers: `Conduit/Services/AppState+Widgets.swift` (publishWidgetSnapshot builds the widget and Share extension choices from the chats list), `Conduit/Services/AppState+WidgetLaunch.swift` (prepareWidgetLaunch says a choice no longer listed is unavailable), `Conduit/Services/AppState+ShareDraft.swift` (deliverSharedDraft's fallback to the chat on screen)
- Worker Log: `Conduit/Views/Kanban/KanbanWorkerLogScreen.swift`
- Tests: `ConduitTests/SessionContentSearchTests.swift`, `ConduitTests/VoiceChatFinderTests.swift`, `ConduitTests/MessageNormalizerTests.swift`, `ConduitTests/SidebarLayoutTests+AllProfiles.swift`, `ConduitTests/AppStateChatResumeTests.swift` (testOpeningAKanbanWorkerPointsAtTheBoard, testAutomaticReturnRetiresASavedKanbanWorker, testAutomaticReturnDoesNotRetryAKanbanWorkerByItsStoredID), `notifier/tests/test_watch_chats.py`

**Rulings**
- Kanban workers aren't chats: lists, search and voice leave them out with `exclude_sources`, as Desktop does, and the board's Worker Log shows them. The session normalizer drops them too, so a list whose source doesn't filter (projects, `session.list`) can't show one. Classic voice needs nothing: Hermes' `session_search` already hides `kanban` (2026-10-26, #1305, tester report via Eric).
- A worker reached anyway (a link, a cached row) says it belongs to the board and points at its Worker Log instead of "Failed to restore this conversation" (2026-10-26, #1305).
- A 4132 counts as "not found" everywhere a missing chat is handled: a worker saved as the last conversation is retired on the next return (the newest chat opens instead, and its stored id isn't tried, since Hermes refuses a worker under any id) and a notification for one isn't retried; only the message differs (2026-10-26, #1305 review).
- A launcher widget still holding a worker (picked or saved before this change) says the conversation is unavailable, since the worker isn't in the chats list any more; it doesn't try the resume that would show the board message. A share sent to a worker from a snapshot written before this change goes the same way: the draft lands in the chat on screen with "Conduit couldn't open the chat you picked". The next snapshot, written once the app reads its chats list, has no workers (2026-10-26, #1305 review).
- Rows saved before this change stay in the saved chat list until a full, non-empty read replaces them: a saved `SessionSummary` keeps no raw Hermes source (a worker is `.other`), and storing one for that window isn't worth the code (2026-10-26, #1305 review).

**Open gaps**
- A project card's count is Hermes' `session_count`, which may include workers in the project's folders; only the fallback (counting previews) leaves them out.
- A worker's transcript (its messages, not the log) can't be read in Conduit. Hermes would serve it read-only over `GET /api/sessions/{id}/messages`; a read-only view is the maintainer's call.

**Checked:** 2026-10-26, #1305 (with the Share extension's picker).

## Bars lists scroll under

The bars a screen's list or transcript scrolls under, and the fade under
them: a chat's composer bar, the tab bar's clearance, and the list headers.

**Siblings:** the chat composer bar (chats, project chats, Bot Chat) · group
rooms' composer bar · the tab bar's clearance under the Chats, Bots and Tasks
lists and Settings' pages · the Chats, Bots, Tasks and Capabilities headers ·
iPhone, iPad and Mac · iOS 26 and earlier · text: no Settings caption or doc
describes them

**Code**
- Bar and fade: `Conduit/Views/V2/V2TopBar.swift` (v2EdgeBar, V2SystemScrollEdge, V2LegacyScrollEdge, V2ScrollEdgeBackground)
- Composer bars: `Conduit/Views/ChatView.swift` (bottomBar), `Conduit/Views/GroupChatView.swift` (bottomBar)
- Tab bar: `Conduit/Views/V2/V2Shell.swift` (tabBarClearance, V2TabBarClearance, V2LegacyTabBarEdge)
- Headers: `Conduit/Views/V2/V2ChatsView.swift`, `Conduit/Views/V2/V2BotsView.swift`, `Conduit/Views/V2/V2TasksView.swift`, `Conduit/Views/CapabilitiesView.swift` (v2EdgeBar(.top) with V2LegacyScrollEdge)

**Rulings**
- On iOS 26 a bar is a `safeAreaBar` with the system's soft scroll edge. Before iOS 26, and on a Mac, it is a `safeAreaInset` over Conduit's own fading material. A bar and its fade read the same switch (`V2SystemScrollEdge.isUsed`), so they always agree (2026-10-27, #1397: on macOS 27 the composer bar's edge hid the transcript well above the composer, #1357).

**Open gaps**
- The Mac fallback isn't confirmed on macOS 27; it waits on the reporter's TestFlight check (#1357).
- The system navigation bar over a chat keeps the system's top edge on a Mac too (`V2FadingBarBackdrop`, `V2SoftTopScrollEdge` in `Conduit/Views/ChatView.swift`): it is the navigation bar's own, not a bar of ours, and #1357 only showed the bottom. If macOS 27 draws it too tall as well, it moves to the same switch.

**Checked:** 2026-10-27, #1397.

## Readable width on wide windows

How wide a screen's content runs on an iPad, a Mac or a landscape phone,
where a phone layout would otherwise run the whole window.

**Siblings:** chat surfaces (chats, project chats, Bot Chat and group rooms
share the chat screen, so its column) · the chat beside the list and with the
list hidden · the drawer shell's chat (Appearance, V2 off, with or without
the persistent sidebar) · the LAA Mac window's Chat detail column
(`LAAMacChatsSection`, no cap of its own) · Settings' pages · a Chats or Bots list shown alone ·
the call screens (Classic, live calls, live voice consent) · the sign-in
screens (their own column) · cards and pictures whose kept heights depend on
the column's width (see Cards drawn in web pages) · the chat's text on a
wide column (transcript, step rows and cards, timestamps and the reply's
buttons, the composer, group rooms; the list beside it keeps its size) · text: no Settings caption or doc gives a
width, and Chat text size's caption is about its slider, which still applies
on top

**Code**
- Widths and the modifier: `Conduit/Views/Components/ReadableContentWidth.swift` (ReadableWidth.chat(available:), chatMax, chatShare, chatTextSteps(column:), readableChatColumn, chatColumnWidth; LAA Mac: chatWideColumn, macWideTextScale, macBubbleShare), LAA's bubbles `Conduit/LAA/Owner/LAAMessageSender.swift` (LAASender.bubbleMaxWidth(column:)), the Mac window's fixture `Conduit/LAA/Mac/LAAMacChatsSection.swift` (-LAA_MAC_CHAT_FIXTURE, DEBUG)
- Chat column: `Conduit/Views/V2/V2ConversationScreen.swift` (readableChatColumn()), and the drawer shell's in `Conduit/Views/RootView.swift` (chatNavigationContent)
- Text on a wide column: `Conduit/Views/Components/ChatTypography.swift` (ChatTextAppearance.widthSteps, ChatTypography.boosted, font(for:appearance:environmentCategory:), chatWidthTextSteps), read at the chat's root in `Conduit/Views/ChatView.swift` (chatTextSize) and a room's in `Conduit/Views/GroupChatView.swift` (chatTextSize); the spots that resolve against the column's already-stepped size: `Conduit/Views/Components/MarkdownText.swift` (markerFont), `Conduit/Views/ChatView.swift` (bodyLineHeight; the cards' UIKit text through `UIFont.preferredFont(forTextStyle:in:)`: ReviewSummaryCard, ModelChangeSummaryCard, ToolRawTextSection, ClarifyCard, ClarifyQuestionRow, ApprovalCard, InputPromptCard), `Conduit/Views/GroupChatView.swift` (GroupApprovalCard)
- Markdown receives the current SwiftUI size category at its root, including any column size step, and keys its render cache on that appearance: `Conduit/Views/Components/MarkdownText.swift`, `Conduit/Views/Components/ChatTypography.swift`; tests: `ConduitTests/SettledMessageIsolationTests.swift`.
- List shown alone: `Conduit/Views/V2/V2Shell.swift` (ReadableWidth.list)
- Settings: `Conduit/Views/AuxiliaryViews.swift` (ReadableWidth.settings)
- Calls: `Conduit/Views/VoiceConversationSheet.swift`, `Conduit/Views/LiveVoiceCallSheet.swift`, `Conduit/Views/LiveVoiceConsentViews.swift` (ReadableWidth.call)
- Sign-in: `Conduit/Views/Login/LoginScreens.swift` (LoginReadableWidth, 560 pt scaled with the text size)
- LAA Catalyst compact window and content cap: `Conduit/ConduitApp.swift`, `Conduit/LAA/Mac/LAAMacWindow.swift`
- Tests: `ConduitTests/LAAMacCatalystTests.swift` (testWindowSizeConstants; constants only), `ConduitTests/V2SplitLayoutTests.swift` (testChatColumnWidensWithTheWindowUpToItsCap, testChatTextStepsUpWithTheColumn, testWideColumnStepsResolveTranscriptFontsAtTheLargerSize)

**Rulings**
- LAA Catalyst keeps the compact one-column shell and caps it in the center of a wider resizable window. Its scene derives resize limits from the root content so the initial size does not also become the maximum; the upstream iPad and Mac layouts below remain unchanged.
- Widths follow the window, not the device (2026-10-19, #949).
- A chat's column is 760 pt until the chat's width passes about 1056 pt, then takes 72% of it, up to 1040 pt: an iPad beside the list keeps 760 pt, a maximized Mac or iPad window gets a wider column, with the list shown or hidden, in V2 and the drawer shell alike (2026-10-26, #1320, Eric: the column was too narrow on a maximized window). This replaces the 2026-10-23 ruling (#1169) that kept 760 pt with the list hidden.
- A wider chat column shows bigger text rather than longer lines: the column's text goes up one system text size for each size whose lines still hold as many words as the 760 pt column does (none beside the list on an iPad, two with an iPad's list hidden, three on a maximized Mac). Everything in the column steps together, its chrome (timestamps, the reply's buttons, banners) with its text so they keep their proportions: transcript, thinking, step rows, cards, the composer and group rooms, on top of the user's Dynamic Type and the relevant chat or input text-size setting (group responses follow the chat setting, while composer fields use the separate input setting); it stops at the largest standard size, so an accessibility size stays as set. The list beside the chat and the top bar keep their size: the list's column doesn't widen (Eric, 2026-10-27, #1393: maximized on a Mac the chat looked small in a big empty space).
- LAA employee Chat on Mac Catalyst uses the Work Session pane's 936 pt reading-width cap (`LAADesktopMetrics.readingWidth`) and no wide-window text-size step (HO-30). The shared transcript sets a separate prose measure. This replaces the LAA-only 1600 pt expansion; iPhone, iPad and upstream rules are unchanged.
- Settings (720 pt), a list shown alone (720 pt) and calls (640 pt) keep fixed widths: rows, cards and captions don't read better wider. The sign-in screens keep their own 560 pt column, which follows the text size (2026-10-26, #1320).

**Open gaps**
- The Mac Catalyst window's actual dimensions, safe area and title bar still need measurement on the Mac; the unit test checks constants only.
- Resizing a wide window changes the chat's column, so a card or picture's kept height is for another width and it grows once more (the gap in Cards drawn in web pages).

**Checked:** 2026-11-25, laa/v2-chat (HO-30: LAA Catalyst Chat pane uses the Work Session width, source checked); 2026-11-24, BUS-504 (the mounted Markdown heading uses the new size after a Dynamic Type change; the shared root covers chat, rooms and rich replies without applying the wide-column step twice); 2026-11-15, laa/mac-wide-chat (LAA Mac: the column to 1600 pt, bubbles to 80% of it, the transcript one type step larger from a 1200 pt column: the Mac window self-rendered at 1280×820 and 2560×1356, light and dark, with the chat fixture; the 1280×820 shot matches master's); 2026-11-09, laa/app-polish-1109 (the LAA Mac Chat column takes the chat's own readable column; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-10-31, BUS-322: Catalyst window size constants; 2026-10-29, d7e98a56: independent input sizing; 2026-10-27, #1393: the chat's text steps up with the column. Earlier 2026-10-26, #1320.

## Voice on a profile the dashboard didn't start with

Voice and Watch calls, chat takeover, Desktop views, predictions, and
making a room with linked people and getting a Hermes ready for rooms, on a
profile other than the one the Hermes dashboard started with. Hermes 0.22.3+ (PLG-3) runs such a profile's plugin requests in
a plugin host of its own, which carries no WebSockets and none of the
dashboard process's state, so these routes take the profile as
`?conduit_profile=` and stay in the dashboard (#1336).

**Siblings:** Local Live (status, key, the call socket, Classic's speak
socket) · Classic voice listening on a speech server · Grok Live's relay
socket · Watch calls (tool grant, revoke, audio status and prepare) · chat
takeover (claims are judged by the dashboard's pid) · Desktop views (the
hook watches the dashboard's gateway) · predictions (they fork the gateway's
chat) · the plugin update nudge (the `dashboard-profiles` capability) · Local
Live's reason when it runs in a plugin host · Linked Rooms' new drafts and
room setup (their own capability, `room-dashboard-profiles`), and the setup's
restart, which a plugin host never starts · the notifier README and
CHANGELOG · not needed: Gemini, Qwen and GPT-Live tokens, Grok Live's status,
the speech server's status and test (they read the profile's settings and dial
the server over plain HTTP), Hermes calls, chat on screen and the other routes
kept in the profile's home (plain HTTP and files, which work in the host), and the turn surface (sent without a
profile, so it already reaches the dashboard)

**Code**
- App: `Conduit/Services/DashboardPath.swift` (conduitProfileParameter), `Conduit/Services/NotifierPluginStatus.swift` (dashboardProfileParameter, usedCapabilities), `Conduit/Voice/LocalLive/LocalLiveClient.swift`, `Conduit/Voice/GrokLive/GrokLiveClient.swift`, `Conduit/Voice/HermesVoiceGateway.swift` (profileParameter, rebuilt by AppState's read-aloud currency check when it changes), `Conduit/Voice/SpeechServerTranscription.swift`, `Conduit/Voice/SpeechServerSpeech.swift`, `Conduit/Voice/HermesVoiceConfigurationService.swift`, `Conduit/Watch/WatchToolGrantClient.swift`, `Conduit/Services/ChatTakeover.swift`, `Conduit/Services/AppState+Predictive.swift`, `Conduit/Services/AppState.swift` (the Desktop views read), `Shared/LocalLive/LocalLiveProtocol.swift`
- Notifier: `notifier/dashboard/plugin_api.py` (_conduit_route_profile, LOCAL_LIVE_PLUGIN_HOST_REASON, ROUTE_CAPABILITIES; post_room_draft, get_room_setup, post_room_setup and _restart_room_gateway's plugin host guard), `notifier/README.md`, `notifier/CHANGELOG.md`, `notifier/upstream/contract.yml` (the notes on these routes and the plugin host flag)
- Tests: `ConduitTests/HermesVoiceGatewayTimeoutTests+LocalLive.swift`, `ConduitTests/ChatTakeoverTests.swift`, `notifier/tests/test_local_live.py`, `notifier/tests/test_grok_live.py`, `notifier/tests/test_room_setup.py`, `notifier/tests/test_room_invites.py`

**Rulings**
- A workaround until Hermes' plugin host carries WebSockets (asked for on NousResearch/hermes-agent#140051). Conduit sends `?conduit_profile=`, which Hermes doesn't route on, only to a plugin that lists `dashboard-profiles`; an older plugin keeps `?profile=`. The plugin scopes the route to that profile after Hermes' own consent check there, and refuses a Hermes Desktop ticket for any profile but its own, as `?profile=` does (2026-10-27, Eric, #1336).
- The dashboard's own profile ("default") goes without `?conduit_profile=`. With `dashboard-profiles` the Grok Live and listening sockets leave it out too; with an older plugin they keep the `?profile=default` they always sent. Hermes' own `/api/audio/*` routes (Classic's speak and transcribe) aren't plugin routes and keep `?profile=`.

- Which routes need it: those that read the dashboard process's own state (its gateway's chats, Hermes' websocket auth, Local Live's key registry and calls, the Watch bridges) or open a socket. A route that only reads and writes the profile's home works in the host and keeps `?profile=`.
- Linked Rooms' `POST /rooms/drafts` and `GET`/`POST /rooms/setup` take it too: a draft starts in the room service of the profile's session authority, which only the dashboard has (made in a plugin host, it starts in the legacy service), and the setup writes the installation's `.env` and restarts the gateway as the dashboard does. They have their own capability, `room-dashboard-profiles`, since a plugin that lists `dashboard-profiles` without them would act for the dashboard's own profile. `/rooms/choices`, `/rooms/defaults` and `DELETE /rooms/sessions` keep `?profile=`, and the Links, invites and approvals routes take no profile. A setup served in a plugin host (an older Conduit's `?profile=`) saves but never restarts the gateway, which came back with the host's environment, Hermes' plugin host flag among it, and `restart.error` says so (2026-10-27, notifier #419).

**Open gaps**
- Drop the workaround once Hermes' plugin host carries WebSockets.
- Pulse's app side is on its branch, not main: when it calls its routes for such a profile, check them against this entry.
- Linked Rooms' app side, on the `linked-rooms` branch, sends `?profile=` to the setup until C3, which sends `?conduit_profile=` to it and to new drafts when the plugin lists `room-dashboard-profiles`. Until then the branch's setup for such a profile saves without restarting the gateway and says to restart it. Of the rooms routes, only a draft starts Linked Rooms' loops, so one made with `?profile=` (an older plugin) starts them in the plugin host too, where they wait on the lease the dashboard holds.

**Checked:** 2026-10-27, #1360 with notifier #419 (Linked Rooms' drafts and setup); #1344 with notifier #412 (every plugin route checked for the dashboard process's state).

## Running and Needs approval in the chats list

Which listed chats show Running (a turn on Hermes) or Approve (Hermes waits on
the user), read from the dashboard's live registry (`session.active_list`)
and, for the open chat, from its own turn.

**Siblings:** the Chats list's rows and nests ("1 running · 1 to approve") ·
All profiles (another profile's rows) · a project's page (its rows and header
count) and the Projects view's running counts · the Status filter's Running
and Needs approval, and the filter's amber dot · iPad and Mac beside the open
chat (the list or a project's page stays on screen) · the drawer shell's
sidebar (V1, polls whenever it shows) · the open chat's own Working line ·
the Lock Screen's Live Activity, settled from the same reads (Reply progress
signals) · not needed: Bots (a bot's chats live in the bot's own list), CarPlay's
and the widget's pickers (no status), and no Settings caption or doc names it

**Code**
- Status: `Conduit/Services/AppState.swift` (sessionLiveStatus, refreshLiveSessionStatuses, recordActiveListEvidence, chatListPollTick, readPendingCatalogChange, laaMacWindowOnScreen, laaMacOnScreenChanged), `Conduit/Services/SessionLiveStatusIndex.swift`, `Conduit/Services/PowerPolicy.swift` (ChatListPollPacer)
- Mac window visibility: `Conduit/LAA/Design/LAAAppActivity.swift` (`LAAAppActivityState.isOnScreen`, `LAAAppActivityState.shouldPoll`, `LAAAppActivity.readMacAppKitSnapshot`, `syncFromAppKit`, `EnvironmentValues.laaWindowOnScreen`, `laaTrackWindowOnScreen`), `Conduit/LAA/Mac/LAAMacShell.swift`, `Conduit/LAA/Work/LAAWorkDesktop.swift`, `Conduit/LAA/Work/LAAWorkProjectHome.swift`, `Conduit/LAA/Work/LAAWorkSessionDetail.swift`, `Conduit/LAA/Work/Decisions/LAADecisionBoard.swift`, `Conduit/LAA/Work/Decisions/LAADecisionDetailView.swift`, `Conduit/LAA/Today/LAAWorkHub.swift`, `Conduit/LAA/Studio/LAAStudioHome.swift`, `ConduitTests/LAAMacCatalystTests.swift` (testOffScreenMacWindowPausesChatListReadsAndCatchesUpOnReturn, testShouldPollGatesMacOffScreenWindowsAndPreservesSideBySideAndIOS, testAppActivityMacBackgroundLaunchSeedsInactiveAndOccludedFromAppKitSnapshot, testReadMacAppKitSnapshotInspectsLiveNSApplicationOnCatalyst), `ConduitTests/LAAWorkDesktopTests.swift`, `ConduitTests/LAAStudioTests.swift`
- Rows: `Conduit/Views/V2/V2SessionRow.swift` (V2SessionStatus, v2RowStatus), `Conduit/Views/V2/V2ChatsView.swift` (the poll's task, showsLiveRows, nestSummary, V2ProjectRow), `Conduit/Views/V2/V2ProjectPage.swift`, `Conduit/Views/SidebarView.swift`
- What the list column shows: `Conduit/Views/V2/V2Shell.swift` (V2SplitLayout.showsChatRows)
- Tests: `ConduitTests/AppStateChatResumeTests.swift` (testOpenChatLiveStatusPrecedence, testAnotherProfilesRowInAllFollowsTheRegistry), `ConduitTests/V2SplitLayoutTests.swift` (testV2ListColumnKeepsLiveRowsBesideTheChat)

**Rulings**
- The open chat's own turn decides its Running once known; Needs approval from the registry outranks it (#454).
- The dashboard's registry lists every profile's live chats (checked on Hermes 0.22.5, with or without a `profile` param), so another profile's row in All reads it too. A chat left running for one in another profile keeps Running, as one in the same profile does (2026-10-27, #1369, issue #1353).
- The registry is read while the list or a project's page is on screen. Beside the open chat on a wide window both stay on screen, so the poll keeps running there; one column, a chat pushed over them stops it (2026-10-27, #1369, issue #1353).
- LAA Mac: the scene stays active while the app is hidden or every window is covered or miniaturized, so "on screen" also needs a visible window (`LAAAppActivityState.isOnScreen`; unfocused but visible still counts). Without one, the list's poll, the open chat's check and `sessions.changed` read nothing; the change stays pending and is read, with the poll and check starting over, as soon as a window shows (2026-12-10: a fully covered window re-read the 1,487-row catalog every ~5 s). On 2026-12-11, `LAAMacShell` also propagates `laaWindowOnScreen` down the SwiftUI environment via `laaTrackWindowOnScreen()` (deduplicated on `isOnScreen` so Cmd-Tab focus switches do not invalidate views) so Work sessions/projects/project home/session long-polls/tasks/hub boards/decision detail and Studio snapshot/job polls pause off-screen and resume immediately on return, while `LAADecisionBadgeSync` steps down from 15 s to 60 s off-screen to keep the Dock badge current with 75% fewer Bridge calls. On 2026-12-12, `LAAAppActivity` on Mac Catalyst was updated to seed and reconcile `appActive`, `appHidden`, and content-window occlusion directly from AppKit (`NSApplication.sharedApplication` + `windows` via ObjC runtime, filtering out non-content helper windows and excluding closing windows on `NSWindowWillCloseNotification`), preventing UIKit's `didBecomeActive`/`didActivate` startup notifications during background `open -g` launches (such as `laa-mac-place` relaunches) from falsely holding `isVisibleActive` / `isOnScreen` true when unfocused or occluded.

**Open gaps**
- Rows carry no profile, so a running chat in one profile lights a row of another with the same stored id (a profile copied with its chats) while that turn runs.
- After a send, the registry can read the turn as not started yet, and the next read comes 4 s later: a chat left within those seconds goes without Running until then.

**Checked:** 2026-12-12, laa/mac-activity-catalyst-20261212 (Mac Catalyst AppKit snapshot seeding & UIKit startup reconciliation in LAAAppActivity); 2026-12-11, laa/mac-offscreen-poll-20261211 (Mac off-screen polling gate extended to Work, Studio, and Decisions); 2026-12-10, laa/mac-offscreen-poll-20261210 (Mac off-screen read pause); 2026-10-27, #1369.

## Feature map rules

How a change brings its connected features along, and how this map stays
current with nobody tending it.

**Siblings:** CONTRIBUTING.md (the full rules) · this map's intro · the PR
template · the reviewer prompt · the notifier's CONTRIBUTING.md, PR template
and reviewer prompt · the map check in CI · README.md and docs/CI.md, which
point at the map and its check

**Code**
- Rules: `CONTRIBUTING.md`, `docs/FEATURE_MAP.md` (the intro and the sibling sets), `.github/pull_request_template.md` (Siblings)
- Reviewers: `.github/workflows/opencode-review.yml` (the Connected features focus area)
- Notifier: `notifier/CONTRIBUTING.md`, `notifier/.github/pull_request_template.md`, `notifier/.github/workflows/opencode-review.yml`
- Map check: `scripts/check-feature-map.py` (paths, entry shape, and on a PR the Checked line of each entry it edits; on a PR into `pulse` or `linked-rooms` that merges main, main's maps where the PR and its base meet main tell which entries came from main), `scripts/tests/test_check_feature_map.py`, run by `.github/workflows/ci.yml` (Feature map paths exist; a PR into `pulse` or `linked-rooms` runs that branch's copy, whose trigger lists it), its PR number, base map and main's maps pinned by `scripts/tests/test_ci_workflow_contract.py`
- Pointers: `README.md` (Architecture), `docs/CI.md` (the plan job under Jobs)

**Rulings**
- A checked-in map, a Siblings section in every PR, and rulings in each entry; a sibling left out without a reason is a major review finding (2026-10-23, #1167, Eric).
- Nobody tends the map separately: the PR that changes a feature updates its entry, adds one for a connected feature that has none, adds a sibling an earlier change missed, and records the maintainer's rulings with the date and the PR (2026-10-24, #1178, Eric).
- CONTRIBUTING.md holds the full rules. The intro, the PR templates and the reviewer prompts each carry the part their reader needs, so a rule change starts in CONTRIBUTING.md and then reaches each copy (2026-10-24, #1178).
- The notifier's reviewers can't read this map, so a notifier PR names its entry, or the hermes-conduit PR that adds or updates it (2026-10-24, #1178).
- An entry a PR adds or edits names that PR on its Checked line, and CI fails one that doesn't; a commit is only for an entry seeded from main. A carry PR names both, like "#1188, carried in #1200". The PR template asks for a Siblings line for every sibling the entry lists, Settings and model-facing text included (2026-10-24, #1209, Eric).
- On a PR into `pulse` or `linked-rooms` that merges main, an entry main changed between where that branch last met main and where the PR meets it, and that matches main's copy there, came in with main and keeps main's Checked line, so bringing main into the branch doesn't name the merge on every entry main changed. A PR into either that doesn't merge main gets no such pass, and neither does an entry main didn't change (2026-10-25, #1248; the first such merge after #1209 failed the check on 48 entries). `linked-rooms` gets the pass as `pulse` does, since Eric asked for the Linked Rooms app side on a branch like `pulse` (2026-10-26, #1287).
- A refactor that changes no behavior and no user-facing or model-facing text (moving code, or changing how state is stored or observed) has no siblings: its PR says "No mapped feature" and adds no new entry, and reviewers don't ask for one. If it moves code an entry's Code lists, it updates those paths and the Checked line (2026-10-25, #1271, Eric; reviewer prompts and notifier copies in #1273 and notifier #377).

**Open gaps**
- A connection nobody has noticed yet isn't caught by any check; it goes in the first time a fix turns it up.
- A notifier PR that moves a file listed here fails the next hermes-conduit PR's map check, not its own.
- A PR that changes a mapped feature's behavior without touching its entry isn't caught by CI; a reviewer flags it (minor). A refactor that changes no behavior is exempt unless it moves a listed path.
- On a merge of main into `pulse` or `linked-rooms`, an entry both sides changed that the merge settles on main's copy keeps main's Checked line, so CI doesn't flag dropping the branch's edit; a reviewer checks that choice. CI only sees content, and that copy is main's word for word.
- If GitHub can't say whether a PR into `pulse` or `linked-rooms` merges main, or can't give main's maps, the step warns and checks without them, so a merge of main fails on the entries it brings in until a re-run.

**Checked:** 2026-10-26, #1314.

## LAA branding and root settings

**Siblings:** Hermes sign-in and permission descriptions · the five tab roots and Settings sheet · Bridge pairing and employee calls · iPhone and Watch widgets · sharing and notification extensions · the upstream app

**Code**
- LAA build branding, localized bundle resources and extension names: `project-laa.yml`, `project-personal.yml`, `scripts/laa/brand-bundle.py`, `scripts/laa/brand-copy.json`, `scripts/laa/check-brand-bundle.py`, `scripts/laa/testflight.sh`, `Shared/LAAProductBrand.swift`, `Conduit/Views/Login/LoginScreens.swift`, `Conduit/Models/AppIconChoice.swift`, `Conduit/Theme.swift`
- Shared type, spacing and controls: `Conduit/LAA/Design/LAAComponents.swift`, `Conduit/LAA/Design/LAAModelDisplay.swift`, `Conduit/LAA/Design/LAATokens.swift`.
- Root Settings and control labels: `Conduit/LAA/LAASettingsAction.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Chats/LAAChatsContent.swift`, `Conduit/LAA/Brain/LAABrainView.swift`, `Conduit/LAA/Assets/LAAAssetsView.swift`, `Conduit/LAA/Today/LAAWorkHub.swift` (LAAWorkToolbar), `Conduit/LAA/Usage/LAAUsageView.swift`, `Conduit/Views/LoginView.swift`, `Conduit/LAA/LAACopy.swift`, `Conduit/LAA/LAAPairingView.swift`, `Conduit/LAA/Call/LAAEmployeeCallView.swift`
- Widgets, Watch and sharing: `ConduitWidgets/LauncherWidgets.swift`, `ConduitWidgets/HermesTurnLiveActivity.swift`, `ConduitWatch/WatchTheme.swift`, `ConduitWatch/ConduitWatchShortcuts.swift`, `Shared/Widgets/WidgetConfiguration.swift`, `Shared/Widgets/WidgetLocalization.swift`, `ConduitShareExtension/ShareDraftSheet.swift`, `Conduit/LAA/Design/LAAColorValues.swift`, `assets/laa/LAAAccent.xcassets/Contents.json`
- Static voice copy and redacted notifications: `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift`, `Conduit/Voice/SpeechServerSpeech.swift`, `Conduit/Voice/VoiceBackgroundJobs.swift`, `Shared/WatchVoice/WatchCallAnswer.swift`, `Shared/WatchVoice/WatchJobRelay.swift`, `Shared/Notifications/NotificationCopy.swift`, `ConduitNotificationService/NotificationService.swift`
- Tests: `scripts/tests/test_laa_brand_bundle.py`, `scripts/tests/test_laa_brand_bundle_check.py`, `ConduitTests/LAABuildBrandTests.swift`, `ConduitTests/LAADesignTokensTests.swift`, `ConduitUITests/LAAChromeUITests.swift`, `ConduitUITests/LAAStaffCallUITests.swift`

**Rulings**
- Only the LAA build replaces product-owned Conduit names, icons and colors with the LAA identity; identifiers, routes, saved content and upstream builds retain their existing values. Generated bundle descriptions keep the source localization and remove the upstream developer's privacy claim instead of assigning it to LAA.
- Personal builds use the LAA icon on the Home Screen and in the app, with a distinct LAA Personal display name. LAA's system accent and Watch/Live Activity colors share the design tokens. User-provided persona, memories, job titles, answers, credentials and addresses are not brand-rewritten.
- LAA Settings omits About and the project-chat filter that LAA's Chats list does not use. Device-data information, cached-chat deletion and open-source notices remain under Data & licenses.
- An unnamed default profile is called Monet in LAA; a name the user saved is kept unchanged.
- App-owned display copy calls the app LAA, the execution engine Work, and profiles AI employees; named employees such as Monet retain their names. Catalog lookup keys, identifiers, protocols and upstream license text stay unchanged. English fallback values cover Localizable and AppShortcuts in every branded bundle.
- The archive inspector checks visible bundle names, localization values and App Intents metadata for upstream product names in the app and embedded targets before TestFlight export. It does not inspect arbitrary runtime content or prove that Swift source literals never reach the screen.
- Data & licenses includes the original app and Liquid Orb MIT notices from `assets/laa/LAAOpenSourceNotices.txt`; the archive inspector requires the shipped copy to match. This is not an audit of every dependency's license.
- On iPhone the app icon in the glass tab bar is the only Settings entry (its card's last row opens the Settings sheet); tab roots and sign-in draw no gear (2026-11-26, owner: the icon replaces the gear). On Mac the sidebar foot shows Hortensia's icon, which opens the same card without the Mac row (the connection line sits above it); ⌘, and the Settings window remain. Earlier rule, now Mac-only: a shared trailing toolbar button opens the same Settings sheet on each tab root, including disconnected Chats. It is the bar's trailing-most button on every tab: on iOS 26 Work's minimized search sits before it (2026-11-09: placed after it, the search had pushed Settings inward on Work alone). The v3 LAA interface keeps English for structural names and uses Japanese for operations, statuses and settings. All root headings share Georgia 34 without a small brand label; toolbar controls use separate 44 pt glass circles. The shared section switcher (`LAASegmentedControl`: Work, Today, Studio) sets its labels at the secondary size (13 pt, scaled with Dynamic Type) so it does not outweigh the rows it switches (owner, 2026-11-11: Work's list text read too large beside its detail screens). Settings groups Connection, Profile, AI employees and App, with Skills and Predictive under App and Usage reached from Work. The pairing sheet uses the LAA surface, input and button tokens in both appearances.

**Open gaps**
- If `redact_content` is enabled, a push that bypasses the notification extension can still show the upstream redacted approval text. The parent reports that the current Mac configuration has `redact_content=false` for every profile (2026-11-01).
- Device rendering and permissions, Watch complications, widget and share presentation, and Mac integration require the respective device checks.

**Checked:** 2026-11-28, laa/v2-design-residual (Today's + stays in the toolbar while the calendars load or fail, disabled instead of removed, so the header no longer jumps); 2026-11-27, laa/v2-design-textmax (the row icons keep a minimum width and widen with large text instead of running into the titles; the owner's initial is sized to its circle, not to Dynamic Type); 2026-11-27, laa/v2-design-polish (Settings' Skills row uses the other rows' icon column); 2026-11-26, laa/glass-tabbar (glass tab bar and icon settings card replace the iPhone gear; Mac sidebar app entry); 2026-11-11, worktree-agent-aa67fa8ebdbcc3c60 (the section switcher at the secondary size; Work's title stays at the shared Georgia 34); 2026-11-09, laa/app-polish-1109 (Settings trailing-most on Work, brand test aligned to the LAA plugin wording; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-11-01, based on 9cff3211 (BUS-330, BUS-331 and BUS-335).

## LAA all-profile notification pairing

The LAA-only Settings action moves the active dashboard's profile notifications
and calls to this iPhone; each profile can be paired back from the App Store app.

**Siblings:** single-profile pairing and automatic pairing · relay and
notification encryption · calls on the same profile pairing · LAA Settings
and rollback instructions · the upstream App Store build

**Code**
- Run and Settings controls: `Conduit/LAA/NotificationPairing/LAANotificationPairAll.swift`, `Conduit/LAA/NotificationPairing/LAANotificationPairAllView.swift`, `Conduit/Views/AuxiliaryViews.swift`
- Existing pairing: `Conduit/Services/AppState+NotifierPluginUpdate.swift`, `Conduit/Services/AppState.swift`, `Conduit/Services/PushNotificationService.swift`
- Tests and instructions: `ConduitTests/LAANotificationPairAllTests.swift`, `ConduitUITests/LAANotificationPairAllUITests.swift`, `Conduit/LAA/NotificationPairing/LAANotificationPairAllFixture.swift`, `docs/LAA_BUILD.md`

**Rulings**
- Read the current dashboard's roster, check each profile's notification
  installation, skip those already on this iPhone, and claim one relay code
  at a time. Key provisioning during the run is limited to the newly paired
  profile. Missing or ambiguous status is a failure, not an unpaired profile.
- Show each outcome and retry only failures, checking their status again first.
  A dashboard switch or installation change stops the run; an in-flight request
  may already have reached the old host and must be checked on retry.
- The App Store build keeps its existing controls. To go back, pair that
  profile from Settings > Notifications in the App Store app; the plugin
  replaces the LAA pairing and does not restore the old pairing automatically.

**Open gaps**
- Simulator push registration and real APNs delivery need a physical iPhone.

**Checked:** 2026-10-29, based on 4cc3a723.

## LAA employee widget

**Siblings:** LAA Home Screen small and medium widgets · Lock Screen rectangular and circular widgets · widget URL routing and voice start · LAA shell's error notice · Usage cards and `docs/laa/USAGE.md` · the upstream launcher widgets (unchanged)

**Code**
- Usage reads and storage: `Shared/Widgets/LAAUsageReading.swift`, `Shared/Widgets/LAAWidgetUsageBuilder.swift`, `Shared/Widgets/LAAWidgetUsageRefresh.swift`, `Shared/Widgets/WidgetSnapshotStore.swift`, `ConduitTests/LAAWidgetUsageRefreshTests.swift`, `ConduitTests/LAAUsage/LAAUsageV2ModelTests.swift`

- Identities and routes: `Shared/Widgets/LAAEmployeeWidget.swift`, `Shared/Widgets/WidgetLaunchLink.swift`, `Conduit/Services/AppState+WidgetLaunch.swift`
- Opening screen: `Conduit/LAA/Chats/LAAEmployeeChatOpening.swift`, `Conduit/Services/AppState.swift` (`laaOpeningEmployeeChat`), `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacChatsSection.swift`
- Widget and images: `ConduitWidgets/LAA/LAAEmployeeWidgetViews.swift`, `Shared/Widgets/LAAUsageProviderMark.swift`, `assets/laa/LAAAccent.xcassets/LAAAntigravityMark.imageset/Contents.json`, `ConduitWidgets/Resources/LAAStaff.xcassets/Contents.json`, `Vendor/LAAKit/Sources/LAATokens/LAAIconImage.swift`, `ConduitWidgets/LauncherWidgets.swift`, `project-laa.yml`
- Snapshot reload and notice: `Shared/Widgets/WidgetSnapshot.swift`, `Shared/Widgets/WidgetSnapshotStore.swift`, `Conduit/LAA/Usage/LAAUsageState.swift`, `Conduit/LAA/Usage/LAAUsageView.swift`, `Conduit/Services/AppState+Widgets.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/Services/AppState.swift`
- Tests: `ConduitTests/LAAEmployeeWidgetTests.swift`, `ConduitTests/LAAEmployeeWidgetConfigurationTests.swift`, `ConduitTests/LAAUsageWidgetTests.swift`, `ConduitTests/LAAUsageWidgetSnapshotTests.swift`, `ConduitTests/LAAUsage/LAAUsageV2SnapshotTests.swift`, `ConduitTests/LAAUsage/LAAUsageBarRenderingTests.swift`, `ConduitUITests/WidgetLaunchUITests.swift`, `Conduit/Services/WidgetLaunchUITestFixture.swift`

**Rulings**
- Direction B 「のぞくモネ」 (owner, 2026-11-27, decision J3): on small and medium the selected employee's hero is enlarged and cropped by the widget edge (small: bottom, height 164 of 170 pt, eye line 134; medium: bottom-left, height 178, eye line 142, clipped at the rule). "LAA" (Georgia 12, +0.11 em) sits over the name (Georgia 20; the widget bundles no display face, and Georgia is the first face of the display stack on iOS) at the top left; Call and Chat are icon-only 20 pt Phosphor line icons from LAA Kit (`LAAIcon.call`, `.chat`) in the link colour at the top right, each in its own 44 pt target; VoiceOver names the destination ("Monet, Call", "All Staff, Chat"). No company icon. Monet（無検閲） has Chat only and its name scales down to 55%. Geometry scales with the widget height and every hero is trimmed to its figure (`hero-1024`, at most 560 px tall), so the eye-line anchor carries to every employee.
- Tinted and clear Home Screens draw the hero `accentedDesaturated`. StandBy (no container background) shows the employee whole (112 pt) instead of cropped. Lock Screen rectangular: the hero peeks from the bottom left of `AccessoryWidgetBackground` beside LAA, the name and one action (phone 電話, or chat 会話 for Monet（無検閲）); circular: the hero peeks from the bottom of the disc (replacing `LAAWidgetMark`, which the upstream launcher keeps). The label and name stop growing at xxLarge.
- Fallback if Usage moves to Console (console-v3 KEEP is provisional): the no-Usage medium of proposals `B-medium-nousage-*` — name 34, hero 265 pt from x 64 with eye line 142 across the width, icons stacked at the top right.
- Since 2026-12-09 (owner) the quota rows are the two AI Ultra accounts only: AI Ultra 5h / 7d, then AI Ultra 2 5h / 7d (`provider.google-ai-pro.quota.*`, `provider.google-ai-pro-ultra2.quota.*`), each account's mark and name on its first row; a later account the feed reports adds its two rows after them, and AI Ultra 2's rows stand before the feed reports it (未取得). Claude Ultra is On Hold and has no row; a snapshot an older build saved keeps its Claude rows' bytes but never draws them. When room runs short every account's 5h row goes at once (`LAAWidgetUsageBuilder.dropSteps`), so both accounts always show the same rows; the 7d rows never go. This replaces the Claude rows and the drop order described below.
- The medium widget gives about 46% of its content width to the employee and actions, with five quota rows on the right (owner, 2026-11-28): Claude Ultra 5h / 7d / Mythos and AI Ultra 5h / 7d (the Ultra account, the same item as the Usage card's top rows; renamed from Gemini (laalabx) on 2026-11-29). Only these two providers are listed; Codex, GPT and API rows never reach the widget. Each provider's mark (`LAAUsageProviderMark`: Claude's issued mark, AI Ultra the Antigravity mark `LAAAntigravityMark` shared with the model picker, not a "G") stands once, in a 16 pt gutter beside its first row; the following rows align under it with no mark, and providers part by 8 pt more than their rows. A row is the period (12, muted), then right-aligned the weekly reset (12, muted, tabular) and the value (13/500 tabular, `%` at 12) in a column as wide as "100%", over the 4 pt square bar running from the period's edge to the value's with the card thresholds; under 25% the value carries ▲ in the caution or critical colour. An unknown row has the period and the empty track only; observation age is not drawn. Reset text shortens, then disappears, then the provider name truncates (`tight`) before rows are dropped; then the 5h rows go, then Mythos (+N). The two 7d rows never go, so Claude Ultra and AI Ultra are on every medium widget (owner, 2026-11-29: the 「Gemini (laalabx)」 name was wider than the column, so every layout with an AI Ultra row failed to fit and the widget showed Claude 7d, Mythos and +3).
- The Usage bars stay filled to the share shown in every rendering mode. Tinted and clear Home Screens (`accented`) keep only each view's opacity and `vibrant` (StandBy, Lock Screen, a background Mac desktop) only its brightness, so outside full colour the track is white at 28% and the fill solid white in the accent group; an opaque track had drawn every bar full (owner, 2026-11-26, laa/fixes-1126). `LAAUsageBarRenderingTests` measures 0, 1, 50, 99 and 100 in full colour, tinted and vibrant, light and dark, at both medium sizes.
- Stable snapshot IDs use `provider.<p>.quota.session|weekly|fable`; old snapshots still fill Codex 7d and Claude 7d. The timeline includes freshness and reset boundaries. Older recorded values stay visible if their reset has not passed; a reset or no observation yields ○. Each WidgetKit-granted reload makes a bounded authenticated Bridge read using the shared Keychain, and requests the next reload after 15 minutes. A phone changes push also refreshes the Usage snapshot. WidgetKit controls delivery.
- Monet and Monet（無検閲） replace the former two swans and the former marketing employee identity; the uncensored employee is text-only. Retired profile IDs are not mapped to new identities. When authoritative discovery reports the saved active profile absent, the app falls back to default; a stale widget link reports an unavailable workspace. The system handling of a previously saved widget selection still needs iPhone acceptance.
- iPhone acceptance: check Monet and Monet（無検閲） names and mascots in Chats and staff details, turn animation, call and text-only behavior, Watch and shortcuts, and reconfigure any existing employee widget whose selection no longer resolves.
- Destinations (owner, 2026-12-04): the selected employee is only the face (hero, name, Usage). Whichever employee is selected, Chat opens All Staff and Call calls Monet (`LAAEmployeeWidgetLinks.chat` / `.call`: Monet's `employeeChat` with no reference, which the app reads as All Staff via `laaEmployeeChatReference`, and Monet's `talk`). Lock Screen's one action follows the same targets (Monet（無検閲）, with no Call button, opens All Staff). The current dashboard travels through the existing widget router; Monet's chat reads the groups list first and resumes All Staff's session by ID, refreshing a rotated session once. Calls use the existing CallKit path and Monet's GPT-Live subscription plan. A missing dashboard or profile is explained in Japanese.
- A Chat link opens Monet's opening screen immediately. It shows the profile-scoped saved transcript if available, or the employee's mascot and name, while the live read finishes. Leaving the chat cancels the opening. A connection failure retains the selected chat and cached messages and exposes a retry.
- Only the LAA extension bundles the resized staff hero images. Colours, spacing, radii and type use the shared LAA design tokens. Final tinted rendering is controlled by WidgetKit. The upstream launcher and its App Store build remain unchanged.

**Open gaps**
- Home Screen tap targets, tint and clear appearances, Lock Screen behavior and signing require an iPhone check.

**Checked:** 2026-12-09, laa/venice-app-text-20261209 (the widget's shown providers and balance-only rule drop the retired provider, leaving Claude API balance-only; `LAAUsageWidgetSnapshotTests`, `LAAUsageV2ModelTests` fixtures updated; parse-checked, tests not run); 2026-12-09, laa/usage-ultra2-onhold-20261209 (rows are AI Ultra and AI Ultra 2, 5h / 7d; Claude Ultra off the widget; 5h rows drop together; `LAAUsageWidgetSnapshotTests`, `LAAUsageV2SnapshotTests`, `LAAUsageWidgetTests`, `LAAWidgetUsageRefreshTests`, `LAAEmployeeWidgetConfigurationTests` through laa-sim on the 440×956 simulator); 2026-12-04, widget-allstaff-monet-20261204 (every selected employee's Chat opens All Staff and Call calls Monet; `LAAEmployeeWidgetConfigurationTests`, `LAAEmployeeWidgetTests`, `LAAChatConnectionTests.testWidgetChatOpensAllStaffWhicheverEmployeeIsShown`); 2026-11-29, laa/usage-1129 (AI Ultra rows read the Ultra account; the 7d rows never drop; `LAAUsageWidgetSnapshotTests` owner-feed renders at 364×170 and 329×155, large to accessibility3, all four families); 2026-11-28, laa/v2-design-residual (the opening screen's empty field and its VoiceOver name read Message, as the live composer does); 2026-11-27, laa/widget-monet-b (direction B in all four families for every employee, StandBy, tinted and the xxLarge cap; `LAAUsageWidgetSnapshotTests` at true size against proposals/B, `LAAEmployeeWidgetConfigurationTests` assets); 2026-11-26, laa/fixes-1126 (Usage bars by opacity in tinted, clear and vibrant modes; `LAAUsageBarRenderingTests` fails on the previous bar); 2026-11-25, laa/v2-chat (laa/v2-usage six-row widget, old snapshot compatibility, reset timeline and 364×170 / 329×155 snapshot coverage); 2026-11-13, laa/usage-credit-expiry (the lapse day of a confirmed balance on the Usage screen, the stated grant as its scale; LAAUsageViewSnapshotTests, Bridge usage tests); 2026-11-12, laa/usage-api-meter (no age note in the widget; balance meters from the last top-up in the widget and the Usage screen; LAAUsageWidgetTests, LAAUsageWidgetSnapshotTests, LAAUsageViewSnapshotTests, Bridge usage tests); 2026-11-12, worktree-agent-a72ca00b571c9030c (seven medium Usage rows; LAAUsageWidgetTests and LAAUsageWidgetSnapshotTests render the live feed's items at 364×170 and 329×155, light and dark); 2026-11-11, worktree-agent-a582bebf107764004 (nanoGPT dropped from the slots and from saved snapshots; Magnific's grant meter; LAAUsageWidgetTests); 2026-11-09, laa/app-polish-1109 on fdd24c03 (opening screen; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-11-02, laa/fixes (expired and failed readings have no number); laa/glass (medium widget: company icon, bare action icons, no observation time); 2026-10-31, laa/usage-widget configuration, snapshot cache and hosted light, dark and accented view renders; based on 7efd7f90 (Task 11c routing). WidgetKit's final Home Screen tint, tap targets and device behavior remain to be checked.

## LAA conversation backgrounds and employee groups

**Siblings:** employee chat and streamed replies · hosted group-room messages and composer · the conversation menu and navigation bar · local photo access and offline copies · the upstream App Store build

**Code**
- Local scope, image downscaling and contrast: `Conduit/LAA/Backgrounds/LAABackgroundStore.swift`, `Conduit/LAA/Backgrounds/LAAConversationBackground.swift`
- Employee group entry, creation and settings: `Conduit/LAA/Chats/LAAChatsView.swift`, `Conduit/LAA/Groups/LAAGroupViews.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/Services/HermesClient.swift`, `Shared/Widgets/LAAEmployeeWidget.swift`
- Existing room, bubbles and controls: `Conduit/Views/GroupChatView.swift`, `Conduit/Views/ChatView.swift`, `Conduit/Views/V2/V2ConversationScreen.swift`, `Conduit/LAA/Staff/LAAEmployeeChatToolbar.swift`, `Conduit/Views/Components/ComposerBar.swift`, `Conduit/Views/Components/GroupRoomComposer.swift`, `Conduit/Theme.swift`
- Bubble choice (the standard bubbles or Liquid Glass): `Conduit/LAA/Backgrounds/LAABackgroundStore.swift` (`LAABackground.Bubble`), `Conduit/LAA/Backgrounds/LAAConversationBackground.swift` (`LAABubbleGlass`, `LAABackgroundPicker`), `Conduit/LAA/Design/Transcript/LAATranscript.swift` (owner bubble), `Conduit/Views/ChatView.swift` (`laaOwnBubbleSurface`, `laaAssistantSurface`)
- Tests: `ConduitTests/LAABackgroundAndGroupTests.swift`, `ConduitUITests/LAABackgroundAndGroupUITests.swift`, `ConduitUITests/LAABubbleGlassUITests.swift` (the picture default, the matrix shots, and a send, streamed reply and long press over the glass with `-LAA_FIXTURE_STREAM`), `ConduitUITests/LAABridgeRealUITests.swift`, `Conduit/LAA/Backgrounds/LAABackgroundUITestFixture.swift`

**Rulings**
- Store a background locally by dashboard, profile, surface and conversation or room id; copy downscaled photos into the app, never upload them, and fall back to paper if the photo is missing. Dim bright photos to keep white body text at least 4.5:1; dim and blur remain adjustable.
- Employee replies use the shared transcript's unframed ink on paper, night, ink and photo backgrounds. Photo headers and controls retain their clear-glass treatment.
- An employee chat's bar keeps a background button beside the call button (photo icon, the call button's 44-point clear glass): it opens the background picker, photo included, through the screen's `LAAConversationFeatures` sheet, as the bar's conversation menu did before the 2026-11-11 header left only the mascot's introduction › 会話の情報 to reach it. That row stays as a second entry (owner, 2026-11-15, laa/chat-background).
- The employee chat's background sheet chooses the owner's bubble only: standard soft wash or Liquid Glass. With no explicit choice, a photo defaults to glass and other backgrounds to standard. The saved choice is per conversation; Reduce Transparency or an unsupported OS draws the solid bubble. Group rooms retain their own renderer and have no bubble choice there.
- Create a hosted room from the seven named employee profiles actually available on the current gateway, with the existing 2–6 member contract and retry identity. Rename only when `groups.rename` is advertised.

**Open gaps**
- The current hosted-room API does not provide member addition or removal; the settings show these actions disabled with a reason.
- Photo picker, Keychain, actual display contrast and glass effects need physical iPhone verification.

**Checked:** 2026-11-27, laa/v2-design-textmax (a group room's title stays at the default text size (touch and hold shows the name large) and the transcript starts, and is cut, below the part of it that hangs under the bar, as a chat's is below its heading, so scrolled lines ("今日") no longer show through it); 2026-11-25, laa/v2-chat (shared transcript replaces employee reply bubbles; background picker still governs the owner bubble); 2026-11-16, laa/glass-real (glass by default over a picture, clear tinted glass on both bubbles; LAA 16 Pro Max-type simulator on iOS 27.0 and the Mac dev build); 2026-11-16, laa/glass-bubbles at 7f19300e (the bubble choice in the background sheet; LAA 16 Pro Max simulator and the Mac dev build); 2026-11-15, laa/chat-background (the bar's background button restored beside the call button; the chosen photo draws behind ChatView through `laaConversationBackground` on the LAA route LAAConversationRoute › V2ConversationScreen; LAA iOS Simulator Debug build on the MacBook); 2026-10-30, based on 1b4bdba5 (LAA v2 Chats entry), c9500886 (employee photo header); 2026-10-29, based on 7b8fc2ba (LAA task 10).

## LAA chaired text meetings

**Siblings:** Chat and Groups room creation · hosted-group replay on iPhone and Mac Catalyst · Hermes room RPC, roster and planner (separate staged patch) · notifier search and preview filtering · upstream group chat (no LAA creation or folding) · chaired Voice (separate feature)

**Code**
- Creation, capabilities and replay: `Conduit/LAA/Chats/LAAChatsView.swift`, `Conduit/LAA/Chats/LAAChatsCopy.swift`, `Conduit/LAA/Groups/LAAGroupViews.swift`, `Conduit/Services/AppState.swift`, `Conduit/Services/HermesClient.swift`, `Conduit/Services/GroupChatModels.swift`, `Conduit/Views/GroupChatView.swift`
- Tests: `ConduitTests/GroupChatModelsTests.swift`, `ConduitUITests/LAABackgroundAndGroupUITests.swift`, `Conduit/LAA/Backgrounds/LAABackgroundUITestFixture.swift`

**Rulings**
- Only Monet and the six seated employees are offered. All seven can be selected when the host advertises `room_chair`. Send Monet's `member_id` and the one-round/ten-message policy when negotiated. A requested chair or private room must not silently downgrade; changing the requested privacy starts a new create identity.
- Enter the agenda in the room composer. Monet's server-marked agenda and conclusion have headings. Only turns explicitly marked as staff for that same discussion fold under the conclusion; pending and old-host turns keep their ordinary rows.

**Open gaps**
- Activation of the staged Hermes/notifier patches and the Bridge conclusion adapter is an integration decision, not an app-side push.

**Checked:** 2026-11-26, b91a58cf (LAA C-1 wire, decoder, and fixture coverage).

## LAA Chat groups

**Siblings:** the Chat list on iPhone and Mac · employee chat, its composer, header and call button · streamed replies and transcript speaker rows · routine delivery (Bridge overlay into Hermes cron) · Monet's relay, completion and proactive notes (hq owner_note, monet_rotate) · pushes and `laa://chat/…` deep links · Hermes `laa.groups.*` and `prompt.submit` (separate runtime patch, hq/harness/hermes-laa-groups.patch) · the conduit_push plugin (hq/harness/conduit-push-laa-groups.patch) · hosted group rooms (kept, hidden from the list)

**Code**
- Model, store, opening and routing: `Conduit/LAA/Groups/LAAGroups.swift`, `Conduit/LAA/Groups/LAAGroupRuntimeWire.swift`, `Conduit/LAA/Chat/LAAChatRuntime.swift` (`LAAChatRuntime.apply`, `LAAChatModelAllowList`, `LAAChatModelPickers`), `Conduit/LAA/Groups/LAAAllStaffFollowups.swift`, `Conduit/Services/HermesClient.swift` (`laaGroupsRPC`, `laaGroupsMemberOptions`, `laa.group.speaker`, `laa_addressee`, global model/effort), `Conduit/Services/AppState.swift`, `Conduit/Services/AppState+WidgetLaunch.swift`, `Shared/Widgets/WidgetLaunchLink.swift`, `Shared/LAANotificationMeta.swift`, `Conduit/LAA/Work/LAAWorkSessionCache.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`, `Conduit/Models/Models.swift` (`ChatMessage.laaSpeaker`)
- Screens: `Conduit/LAA/Groups/LAAGroupChrome.swift`, `Conduit/LAA/Groups/LAAGroupRows.swift`, `Conduit/LAA/Groups/LAAAllStaffFollowupViews.swift`, `Conduit/LAA/Chats/LAAChatsContent.swift`, `Conduit/LAA/Chats/LAAChatsView.swift`, `Conduit/LAA/Staff/LAAEmployeeChatToolbar.swift`, `Conduit/Views/Components/ComposerBar.swift`, `Conduit/Views/ChatView.swift`
- Delivery and follow-up queue: `bridge/src/routines/delivery.py`, `bridge/src/notify/proactive.mjs`, `bridge/src/all-staff-followups.mjs`, `bridge/src/all-staff-report-debt.mjs`, `bridge/src/routes/all-staff-followups.mjs`, `bridge/src/cli-followups.mjs`, `scripts/laa/install-routine-delivery.py`
- Owner-message intake and report-debt zeroization (verbatim items, unanswered questions, report-later promises, owner-reply return gate, stale sweep): `bridge/src/all-staff-intake.mjs` (`laa-bridge followups intake|reply|debt|sweep`), `bridge/src/all-staff-report-debt.mjs`, with readers in the HQ repository's Monet plugin (laa-context, injecting pending items + bounded report debt under `[LAA intake guard]`), `owner_note.py --followup`, and Monet supervisor (`all_staff_intake` + `all_staff_report_debt` job turns, `sweep_verified_reports`, `report_debt` proactive trigger)
- Queued-send stock: `Conduit/LAA/Groups/LAAGroupStock.swift`, `Conduit/LAA/Groups/LAAGroupStockViews.swift`, `Conduit/Views/Components/ComposerUpdates.swift` (`laa_group_stock`, `laa.groups.stock.*`, `laa.group.stock`).
- Composer presence dots (依頼一覧 / 送信予約): `Conduit/LAA/Design/LAAChromeIconButton.swift` (`badgeDot`, `LAAChromePresenceDot`, `laaChromeDotAnchor`), `LAAAllStaffComposerBadges` in `Conduit/LAA/Groups/LAAAllStaffFollowups.swift`; the decision's read-only `relatedFollowups` in `Conduit/LAA/Work/Decisions/LAADecisionModels.swift`.
- Tests: `ConduitTests/LAAGroupsTests.swift`, `ConduitTests/LAAChatRuntimeTests.swift`, `scripts/laa/test-group-runtime-wire.swift`, `ConduitTests/LAAGroupStockTests.swift`, `ConduitTests/LAAAllStaffFollowupTests.swift`, `ConduitTests/LAAOwnerConfirmationQueueTests.swift`, `bridge/test/routine_delivery_test.py`, `bridge/test/notify-audience-proactive.test.mjs`, `bridge/test/all-staff-followups.test.mjs`, `bridge/test/all-staff-intake.test.mjs`, `bridge/test/all-staff-report-debt.test.mjs`

**Rulings**
- Owner, 2026-11-29: the Chat tab reads Groups (All Staff, 定期実行, the owner's own groups), then one staff list (Monet first, the six staff, the uncensored Monet last; no separate Monet rows), then Projects, built only when scrolled to. Hosted rooms are no longer listed (their history stays in Hermes). In the Chat list (iPhone and Mac), All Staff and multi-member groups draw overlapping member faces (main staff first), and 定期実行 draws a dedicated routines emblem (never Monet's single face); each scheduled-run report card in 定期実行 draws its responsible staff member's avatar, name and role badge, and cached transcripts preserve `laaSpeaker` (`OfflineCachedMessage`).
- Every group is one of Monet's conversations kept in Hermes' registry (home laa-groups.json under .hermes): All Staff is Monet's main conversation (monet_rotate moves it), 定期実行 receives every routine report as the reporting staff member, a custom group is its own conversation (deleting archives it). Monet's 1:1 in the staff list is a separate conversation (`Monet｜個別`). All Staff and 定期実行 cannot be deleted; name, members, main staff and context are editable everywhere. The uncensored Monet is never a member and no group data reaches it.
- The addressee selector beside the composer defaults to the main staff and resets on open and after each send. The addressee answers first under its own name; Monet chairs: it may invite 1–3 named members (never everyone), at most 3 non-Monet staff turns and chain depth 2 per owner message (4 when the owner asks for a discussion); a member with nothing to add stays silent.
- Model and effort are one setting per staff member, changed in that member's 1:1 chat and read by every group on each turn; groups have no model pickers of their own.
- Monet's relay notes, completion reports and proactive notices post into All Staff and their pushes open All Staff; routine pushes open 定期実行. The per-chat Routines tab is gone; old reports were copied once into 定期実行 (originals kept).
- A group's call button picks a member with a voice line and starts the existing 1:1 call. The all-staff 壁打ちVoice was removed (2026-11-29); the Bridge lease route stays until no installed build calls it.
- The Stock button appears in supported group chats, excluding 定期実行. It adds text (including a flattened quote) without submitting a live prompt. The server owns the queue and normally dispatches after discussion. Send Now bypasses that wait; Resume clears a hold and returns the queue to normal dispatch. The composer journals the add by client item ID; a timeout never silently restores the draft or creates a pending send. Dispatch events project a live owner bubble and reconcile it by persisted row ID.
- Owner, 2026-12-04 (queued stock showed 中断により停止 after briefly leaving Chat; an image request only opened/closed the tray): only the owner's Stop (the Stop button, `/stop`) or an invalid addressee holds the stock. Interrupting to replace a reply (an attachment sent while busy, a voice barge-in, starting a call elsewhere) sends `session.interrupt` with `laa_stock_hold: false` when the gateway advertises `laa_stock_interrupt_keep`, and the queue keeps draining. A gateway restart, failed turn or failed send is never a hold: the gateway backs off (snapshot `retry`, 15 s doubling to 5 min; restart 5 s grace; a clean turn, Resume or Send Now resets it) and resumes by itself, and a send whose owner row was already written retries against that row (no duplicate). The Stock button only adds: a draft it can't take shows its reason, and the tray opens and closes with its header chevron alone. Pictures (PNG, JPEG, GIF, WebP, BMP; up to 4, resized like a normal send) can be stocked for Monet; the gateway keeps them in Monet's profile images folder (laa-stock) and sends them with that item only; files, videos, voice messages, pending screenshots and pictures for other staff are refused with a reason; a picture item cannot go back to the composer (delete it instead).

- Owner, 2026-12-04 (requests told in All Staff were dropped): every owner message in All Staff is recorded item by item from the owner's own words, read by `message_uid` from Monet's Hermes store (`laa-bridge followups intake record`): one bullet becomes one follow-up carrying the verbatim text (`ownerItems`), an existing item is linked (a repeat reopens a done claim), and only a lead-in, chat or answered question is `none` with a reason; leaving an item out is refused. Until recorded, a message is shown verbatim at the start of Monet's next All Staff turn, which covers interrupted and timed-out turns and messages sent during a turn, and a supervisor job turn picks up one still unrecorded after ten minutes. A follow-up with verbatim items reaches `completed_pending_owner` only with its own evidence for each item (`report-done --check`), never on a worker's summary alone. The app shows these items as before; it does not display `ownerItems` yet.
- Owner, 2026-12-06 (社長確認 overlapped 依頼一覧; counts on the composer buttons were wrong): 社長確認 holds only work stopped on the owner, the Decision Board items the owner has not answered (`needsOwner`) followed by active, approval-locked follow-ups (newest update first); a completion report awaiting confirmation (`completed_pending_owner`) never enters it, whatever its quiet or attention state, and is confirmed in 依頼一覧 only. A decision card names up to two requests stopped on it (`relatedFollowups`, absent on an older Bridge). The three All Staff composer buttons 依頼一覧, 社長確認 and 送信予約 show no count, only one identical right-top accent dot while something waits (依頼一覧: an unconfirmed completion report, never in-progress work alone; 社長確認: the queue is non-empty; 送信予約: a queued stock item); VoiceOver still reads the counts. Every other badge stays numeric.
- Owner, 2026-12-06 (fup_2c0cb486111b): an idle All Staff header pill is one line with no member count; since req_63329dfc28ba it shows the displayed showcase member's name beside its `LAAStaff.role` (`LAAGroupHeader.headerTitle`) instead of "All Staff"; a call, 接続中… or a stall reason still shows under it, and custom groups keep `@addressee · N人` (`LAAGroupHeader.subtitle`).
- Owner, 2026-12-06 (fup_373b92b7bb74): `LAAGroupHeader` and `LAAEmployeeHeader` pull the name pill gently onto the 3D mascot's lower edge via the shared `LAAConversationHeaderLayout.nameOverlap(compact:)` constant (15 pt at the 82 pt 3D / 12 pt at the accessibility 70 pt, req_23be15b3c9e3; the compact pill top meets, never enters, the 44 pt control row) with explicit `.zIndex` separation so the pill tap opens the editor/intro while carousel swipe and side/center taps stay unobstructed; All Staff's top 3D showcase defaults and falls back to Shannon (`laa-cio`) within the closed 4-member allowlist via the versioned `laa.allStaff.headerShowcaseProfile.v2` key so existing devices migrate cleanly without changing All Staff's Monet chair or addressee routing.
- Owner, 2026-12-08 (redundant 社長確認 in All Staff bottom bar): removed the `社長確認` bottom-bar button because owner decisions live on Decision Board; approval-locked active followups (`着手承認`) stay visible, actioned, and presence-dot badged in `依頼一覧` (`LAAAllStaffComposerBadges.followupDot`).
- Owner, 2026-12-10 (retire 依頼一覧 UI into Projects + add 10th standing AI Staff Veritas / Reviewer): removed `LAAAllStaffFollowupButton` (`依頼一覧`) from the All Staff composer bar (`Conduit/Views/Components/ComposerBar.swift`) so all owner requests unify cleanly into `Projects` (`source: owner`, keeping Bridge HTTP compatibility routes alive for pre-update installs); added `.reviewer` (`laa-reviewer`, Veritas, `独立レビュー`) to `LAAStaff` and `LAAGroup.eligible`, bundled Veritas's owner-adopted Candidate C needle-felt mascot pack (`docs/laa/assets/staff/reviewer/reviewer-avatar-512.png`, `docs/laa/assets/staff/README.md`, `Conduit/LAA/Staff/StaffArtMetrics.swift`, `Shared/Widgets/LAAStaffCallActivity.swift`, `ConduitWidgets/Resources/LAAStaffAvatars.xcassets/LAAStaffAvatar-reviewer.imageset/Contents.json`, `ConduitWidgets/Resources/LAAStaff.xcassets/LAAEmployee-reviewer-hero.imageset/Contents.json`) via Google AI Ultra Flow Omni 1.2 Flash, and enabled Veritas in-app calls (`supportsCalls = true`, Gemini Live default `Erinome`, Local/Haru voice slot `reviewer`) after owner class ④ J8 decision (`dec_49ef3d65e69531db`).
**Open gaps**
- Hermes emits no `user.message` for an owner message addressed to a member, so other devices see it after a reload.
- Physical-device acceptance of the group screens is pending.

**Checked:** 2026-12-09, laa/ui-header-avatar-20261209 (compact name overlap 11 -> 12 pt; all-nine `LAAStaff.role` header test with unresolved-profile fallback in `LAAConversationHeaderSnapshotTests`; built from 783732042); 2026-12-09, laa/monet-allstaff-model-sync (`LAAGroupRuntimeWire` canonical `staff[].runtime` & nested `member_options` decoding with legacy fallbacks, `LAAChatRuntime.apply` provider retention on partial same-session/same-model reports, `LAAChatModelPickers` equivalentSessionIDs, cold-allowlist await, lineup-change notification recompute, and `LAAGroupsStore.updateMemberRuntime` sync; `scripts/laa/test-group-runtime-wire.swift`, `LAAGroupsTests` and `LAAChatRuntimeTests` compiled for generic iOS device); 2026-12-06, laa/header-overlap-shannon-20261206 (shared `LAAConversationHeaderLayout.nameOverlap(compact:)` in `LAAGroupHeader`/`LAAEmployeeHeader` with zIndex/hit-test separation; All Staff default/fallback showcase migrated to Shannon `laa-cio` via `laa.allStaff.headerShowcaseProfile.v2` while preserving Monet chair/addressee routing; `LAAConversationHeaderSnapshotTests` and `LAAChatDesignTests`, plus `laa-app-gate pre hortensia`); 2026-12-06, laa/allstaff-owner-confirm-dot-20261206 (社長確認 limited to unanswered owner decisions and approval-locked requests, `relatedFollowups` row, presence dot on the three composer buttons; `LAAOwnerConfirmationQueueTests` and the updated `LAAAllStaffFollowupTests`/`LAAChatDesignTests`; app Release builds through `laa-app-gate pre hortensia`); 2026-12-06, laa/chat-header-lift-20261206 (All Staff idle pill one line, status kept; heading lifted above the control row by `LAAConversationHeaderLayout.topLift`, 14 pt iPhone / 8 pt Mac; `LAAConversationHeaderSnapshotTests`); 2026-12-04, laa/stock-no-pause-20261204 (Stop-only hold, automatic retry with idempotent re-dispatch, add-only Stock button with refusal reasons, Monet picture stock; Hermes groups tests 68/68 plus interrupt, protocol, queue-on-busy, auto-continue, WS and contract suites; `LAAGroupStockTests` sources added, not run: simulator tests abolished 2026-11-27); 2026-12-04, laa/allstaff-anti-drop-20261204 (owner-message intake, next-turn guard and per-item completion gate; Bridge node tests and HQ unittest with a synthetic Hermes store); 2026-11-30, 7d0b0ac3e (laa/chat-group-icons: All Staff/multi-member overlapping faces, 定期実行 routines emblem, responsible-staff avatar on cron report cards, cached `laaSpeaker` preservation); 2026-11-29, 271267f22 (laa/chat-groups: groups, addressee, speaker rows, routing; LAAGroupsTests, Hermes groups tests 15/15, Bridge routine and proactive tests).

## LAA Chats list

**Siblings:** employee widget Chat and existing conversation links · hosted group rooms and group creation · the LAA settings entry · the upstream Chats list and its search · accessibility and offline copies

**Code**
- List, search and real-state mapping: `Conduit/LAA/Chats/LAAChatsContent.swift`, `Conduit/LAA/Chats/LAAChatsModel.swift`, `Conduit/LAA/Chats/LAAChatsView.swift`, `Conduit/LAA/Chats/LAAChatsCopy.swift`, `Conduit/LAA/Chats/LAAEmployeeChatOpening.swift`, `Conduit/LAA/Chats/LAAEmployeeChatPreviewModel.swift`, `Conduit/LAA/Chat/LAAChatPresentation.swift`, `Conduit/Services/SessionContentSearch.swift`, `Conduit/Models/Models.swift`, `Conduit/Services/OfflineChatCache.swift`, `Conduit/Services/HermesClient.swift`, `Conduit/LAA/Work/LAAWorkSessionCache.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacSection.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`
- Employee routing and room data: `Conduit/Services/AppState+WidgetLaunch.swift`, `Shared/Widgets/LAAEmployeeWidget.swift`, `Conduit/LAA/Groups/LAAGroupViews.swift`, `Conduit/Services/AppState.swift`
- Placement: `Conduit/LAA/Staff/StaffAssets.swift` (`LAAStaff.placement`)
- Tests: `ConduitTests/LAAChatsTests.swift`, `ConduitTests/LAAChatVisibilityFilterTests.swift`, `ConduitTests/LAAStaffPlacementTests.swift`, `ConduitUITests/LAAChatsUITests.swift`, `Conduit/LAA/Chats/LAAChatsFixtureView.swift`

**Rulings**
- New chat and Settings share one glass in the navigation bar and search is a glass capsule; rows stay opaque (2026-11-02).
- 2026-12-14 (owner directive `req_f5e74b25b7fa` / `fup_a95a0970c314`): Chat Projects completely retired from Hortensia (iOS/Mac) and Bridge (`/v1/chat-projects*` returns 404); Staff Chat, All Staff, Work › Projects, and Bridge `/v1/gemini-web/{status,delegations*}` (Ultra2 background routines/delegations) remain intact (`bridge/src/gemini-web/service.mjs`, `bridge/src/routes/gemini-web.mjs`, `bridge/test/gemini-web.test.mjs`).
- 2026-12-13: Only custom group rows offer a context menu and swipe to request deletion. Confirm the named group before `laa.groups.delete`; All Staff and Routines are protected by kind and ID. New Session can refresh the live engine catalog for manual text-only Dots (`bridge/src/sessions/availability.mjs`, `Conduit/LAA/Work/LAAWorkSessionLauncher.swift`); a staged connector does not make it available.
- 2026-12-13: `Conduit/LAA/Design/Transcript/LAAOwnerCollapsibleText.swift` owns one disclosure per sent row. Group/All Staff, 1:1, cached employee openings, voice/steers and Work rows/echoes defer image views until expansion, even without a caption. The summary counts images; the original text and picture references stay available for retrieval. See `ConduitTests/LAAOwnerCollapsibleTextTests.swift` and `ConduitUITests/LAASessionModelDisplayUITests.swift`.
- Superseded 2026-11-29 by LAA Chat groups (Groups first, one staff list; Chat Projects retired 2026-12-06, briefly restored 2026-12-12, and permanently retired 2026-12-14). On 2026-12-07 (owner request `fup_490a78121994`), dispatch contractor Soap (`薬用石鹸` / `laa-soap`, `LAAStaff.Placement.contractor`) was restored to the single staff list (after seated employees, before uncensored Monet) and to Work task assignment (`TASK_STAFF.soap` / `LAATaskStaff.assignable`, strictly enforced public/workpiece-only with HTTP 400 `task_soap_public_only` on secret/private inputs, fixed Muse runtime in Chat, excluded from Groups/Calls/Watch/Widgets). Retired `laa-monet-dots` remains hidden with no row, search result, or link. `LAAStaff.placement` holds each person's place by profile ID (`laa-monet` Monet, seated staff employees, `laa-soap` contractor): Hermes' `/api/profiles` names no group and the list does not pass through the Bridge, so nothing reported overrides it. Owner decision 2026-12-07 (647c87e04) then made `laa-soap` backend-only for Astrantia's Muse: it left the Chat staff list again (hidden like Dots), and on 2026-12-09 the Bridge stopped offering it for new task assignment (`TASK_STAFF` without soap → HTTP 400 `task_assignee_invalid`); task records stored while it was a contractor stay readable and resumable through `RETIRED_TASK_STAFF.soap` with the public-only rule (`task_soap_public_only`). `ConduitUITests/LAAChatsUITests.swift` asserts the soap row is absent.
- The LAA list shows Monet, every available employee and every hosted room, none folded behind a See all; it has no Recent section (the owner, 2026-11-02; conversations are in Work › Sessions). A room's icon overlaps its members' faces. Employee taps use the widget's saved-or-latest chat route and answer at once with the employee's opening screen (LAA employee widget); room taps keep their existing identity. Search covers names, roles, rooms and room members, and distinguishes an incomplete room read from no matches.
- Employee rows show an unread badge (up to 99+) from the current profile's sessions or the already-loaded all-profile catalog for the same dashboard. Message counts and the device's seen watermark give the count; a known unread flag without a count displays 1, while an unloaded profile has no number. Opening chats uses the existing read-state tracking.
- A row's preview is the latest live row, else the latest cached row, else the roster's `last_session.preview`. An assistant row whose whole text (outer whitespace aside, case-sensitive) is Hermes' no-reply token `[SILENT]` is skipped for the row and time before it; a user's own, inline or quoted token stays. The roster preview has no role, so only an exact token there shows nothing. Records are unchanged (D-16, 2026-11-27).
- Single Hortensia UI visibility filter (`LAAChatVisibility.isInternal` / `isInternalText` / `shows`): Chat transcripts, in-chat search, Chats list previews (`LAAChatsPreview`), cached opening previews (`LAAEmployeeChatPreview.renderable`), and full-text search (`SessionContentSearch`, `#if LAA_BUILD`) hide rows tagged `audience == "internal"`, internal `display_kind` tags (`internal`, `internal_notification`, `session_return`, `monet_inbox`, `session_dispatch`, `supervisor_job`), and deterministic internal Session/Bridge envelopes (handoff slips, Bridge dispatch headers, supervisor job turns, explicit markers, raw Bridge control JSON). Untagged legacy owner/staff history remains visible without deletion or mutation; `ChatMessage` and `OfflineCachedMessage` decode missing `audience` as `nil`. `laa://chat/<profile>` deep links select Chats and open the employee via `WidgetLaunchLink(action: .employeeChat, ...)` on both iPhone (`LAAAppShell`) and Mac (`LAAMacSection`, `LAAMacShell`) while keeping `laa://work/decisions/<id>` and `laa://work/projects/<id>` intact (2026-11-29).
- The connected profile's scheduled jobs show their destination, schedule, next time and enabled state, with links to its last five execution chats. Work's Routines catalog supplies the cross-profile destination groups. The creation actions keep the existing Hermes flows and explain unavailable actions.

**Open gaps**
- The existing hosted-room read returns its first page; the list shows every room already loaded, not undiscovered pages.
- The LAA list does not expose the upstream list's filters, full-text message search, archived sheet, pin ordering or upstream project and artifact controls.
- Dynamic Type, VoiceOver, reduced transparency, small screens, and the employee and group routes require physical iPhone verification.

**Checked:** 2026-12-09, laa/soap-backend-only-20261209 (soap removed from Bridge `TASK_STAFF` with legacy read alias per owner decision 647c87e04; bridge npm test 1584/1584; `laa-app-gate pre hortensia` pass on 196049a97; UI test run pending Xcode Cloud policy); 2026-12-06, d1842ee46 (laa/env-opt-wp4: removed Chat Projects section, header link, store, runtime, Pokémon lookup and tests per owner decision 2026-12-06; Work Projects and upstream project chats unchanged; Mac 1280×820 light/dark before/after captures and `laa-app-gate pre hortensia`); 2026-11-29, 1a6345846 (laa/hortensia-chat-filter: `LAAChatVisibility` internal Session/Bridge filter across Chat, in-chat search, full-text search, list/opening previews, `audience` metadata, and `laa://chat/<profile>` deep link on iPhone/Mac; `ConduitTests/LAAChatVisibilityFilterTests.swift`); 2026-11-28, laa/v2-design-residual (Monet's uncensored variant row sets its name in the same system type as every other row, not Georgia with a Mincho fallback); 2026-11-27, laa/v2-design-textmax (a name and its role show on one line only when both fit whole; otherwise the role is left out, so "Monet" no longer breaks mid-word and a long name no longer cuts the role mid-glyph); 2026-11-27, laa/d16-chat-preview (`[SILENT]` preview skip; `LAAChatsTests` and six neighbouring unit classes 58/58 on the MacBook at d128c5dd, before simulator tests were retired); 2026-11-27, laa/v2-design-polish (search placeholder Search); 2026-11-26, laa/duet (Contractors section removed from the list, search and the group member choice; `LAAStaffPlacementTests`, `LAAChatsUITests`); 2026-11-25, laa/v2-chat (native Chat Projects entry, separate from upstream projects); 2026-11-23, laa/c5-staff-models (Monet, Employees, Contractors (派遣社員: Muse, Monet · Dots), Groups in the list, search, the Mac menu and the group picker: `LAAStaffPlacementTests`; iPhone and Mac shots); 2026-11-09, laa/app-polish-1109 on fdd24c03 (opening screen, larger faces; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-11-03, unread badges and scheduled-chat history; consolidated LAA unit tests 180/180 passed, physical acceptance pending.  2026-11-02, laa/glass (bar and search glass); 2026-11-02, laa/chat-ui (no Recent, everything listed, member faces); 2026-10-30, based on 1b4bdba5 (LAA v2 Chats).

## LAA employee Chat runtime and turn diagnostics

**Siblings:** employee attach and send journal · Hermes web-socket and durable recovery · Chat failure and compaction UI · paired-device diagnostics · Work (separate runtime path)

**Code**
- Contract and adapter: `Conduit/Services/ChatRuntime/ChatRuntime.swift`, `Conduit/Services/ChatRuntime/HermesChatRuntime.swift`, `Conduit/Services/ChatRuntime/HermesChatTimeline.swift`, `Conduit/Services/AppState.swift`, `Conduit/Services/HermesClient.swift`
- Failures, compaction and metrics: `Conduit/Services/ChatRuntime/HermesChatFailure.swift`, `Conduit/Services/ChatRuntime/HermesChatCompaction.swift`, `Conduit/Services/ChatRuntime/ChatTurnMetrics.swift`, `Conduit/Services/StreamEventParser.swift`, `Conduit/LAA/Chat/LAAChatRuntime.swift`
- Tests: `ConduitTests/LAAChatRuntimeConformanceTests.swift`, `ConduitTests/LAAFailedTurnCopyTests.swift`, `ConduitTests/LAAChatConnectionTests.swift`

**Rulings**
- The Hermes adapter exposes typed chat operations, request/turn events, failures and compaction results. Quota, retry and other recognized failure kinds come from structured fields, not provider prose. Unknown failures use neutral copy; the legacy failed-turn display is driven by typed status and display kind.
- A live failed turn shows its typed notice and, on a second line 「理由：…」, the gateway's own reason verbatim: the `error` field of a failed `message.complete` or the `message` of an `error` event (never the assistant `text`, which holds the English boilerplate the notice replaces), whitespace collapsed and capped at 240 characters (`HermesChatFailure.notice`). The reason is never used to classify. An interruption has no reason line (2026-12-09: the Colab chat's privacy-guard refusal, which names the remedy, had been hidden behind the generic notice for five sends).
- A composer send carries one UUID through the journal and typed submit. On hosts advertising native `client_turn_id`, that same ID goes on the wire; legacy hosts keep the durable probe. Recovery reconciles a submission or replay cursor without silently resending it.
- Per-turn diagnostics keep client submit, acceptance, first event/text/visible, completion and settlement times, with absent measurements recorded as null, and how the turn ended: `outcome` `completed`, `failed` (with the typed `failure` code, never its text) or `recovered` (settled by a reconnect). First visible is stamped only while the chat is uncovered (scene active, no list or group room over it; on Mac the window visible and active); a reply that streams behind the list is stamped by the first text or reasoning published after the chat is uncovered, and stays null if it settles while covered (2026-12-09). Turn counters are not filled with session totals. The bounded `chat-turn-metrics.jsonl` journal contains timings and runtime metadata, not prompt, thought or reply text; disk work and batched paired-device uploads are off the event path.

**Open gaps**
- Provider-side counters and native wire turn IDs depend on host support. The client timing fixture does not establish provider generation or rendered-frame latency.

**Checked:** 2026-12-09, laa/turn-outcome-20261209 (turn `outcome`/`failure` and covered-chat visible stamp; `LAAChatRuntimeConformanceTests` on Mac Catalyst); 2026-12-09, laa/chat-failure-reason-20261209 (failed-turn reason line; `LAAFailedTurnCopyTests`, `StreamEventParserTests`, `LAAChatRuntimeConformanceTests` on Mac Catalyst); 2026-12-06, d1842ee46 (laa/env-opt-wp4: dropped Chat Projects sibling and `HermesClient` `laaHasChatProjects`/`laa_chat_projects` hook after owner removal); 2026-11-25, laa/v2-chat (09b2bc4c and 528afc91; typed Hermes adapter, structured failures and compaction, composer-to-wire identity and metrics checked against source and fixture coverage).

## LAA v2 chat presentation

The LAA employee transcript and composer, including the cached opening preview and the pieces shared with Work Session.

**Siblings:** employee header and calls · conversation-specific backgrounds · hosted groups · Markdown selection and media previews · composer drafts and dictation · Work Session (shared transcript and composer conventions) · the Mac window's chat (shared pane width with Work; no edge swipe there) · Work's model and effort pickers (the same component, changed together) · the upstream App Store build

**Code**
- Chat colours, columns, date separators and the composer's Liquid Glass (+, field, send; opaque with Reduce Transparency): `Conduit/LAA/Chat/LAAChatStyle.swift`, `Conduit/LAA/Design/LAATokens.swift`, `Conduit/Views/ChatView.swift`, `Conduit/Views/GroupChatView.swift`
- Shared transcript and reading register: `Conduit/LAA/Design/Transcript/LAATranscript.swift`, `Conduit/LAA/Design/LAAReadingStyle.swift`, `Vendor/LAAKit/Sources/LAAFonts/`, `assets/laa/LAAOpenSourceNotices.txt`, `Conduit/Views/Components/MarkdownText.swift`, `Conduit/Views/Components/MarkdownProseRun.swift`
- Live thought, working control and native links: `Conduit/LAA/Chat/LAAChatLiveThoughtRow.swift`, `Conduit/LAA/Chat/LAAChatWorking.swift`, `Conduit/LAA/Chat/LAAChatLabels.swift`, `Conduit/LAA/Design/Transcript/LAAWorkingControl.swift`, `Conduit/LAA/Design/Transcript/LAASubagentGroup.swift`, `Conduit/LAA/Design/Transcript/LAAFileLinks.swift`, `Conduit/LAA/Design/Transcript/LAAFileOpener.swift`, `Conduit/LAA/Design/Transcript/LAAStreamingText.swift`
- Each employee's thinking word, its hold per wait and its spoken form: `Conduit/LAA/Staff/LAAStaffThinking.swift`, `Shared/Widgets/LAASpokenWords.swift`, `Shared/Widgets/HermesTurnActivity.swift`, `ConduitWidgets/HermesTurnLiveActivity.swift`, `Conduit/Services/LiveTurnActivities.swift`, `Conduit/Services/AppState.swift` (turnState, send), `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`
- Composers: `Conduit/Views/Components/ComposerBar.swift`, `Conduit/Views/Components/GroupRoomComposer.swift`, `Conduit/Views/V2/V2ConversationScreen.swift`; the shared 36 pt glass buttons `Conduit/LAA/Design/LAAGlassActionButton.swift`
- The composer's model and effort pickers, from what Hermes reports for the chat's running agent: `Conduit/LAA/Chat/LAAChatRuntime.swift` (LAAChatRuntime, LAAChatModelOperations, LAAChatModelCatalog, LAAChatModelPickers), fed by `Conduit/Services/AppState.swift` (applyRuntime, the modelUpdate event, setReasoningEffort, laaApplyChatModelReport) and switched through `HermesClient.modelOptions`/`setModel` and `runModelPickerSwitch` (`Conduit/Views/ModelPickerView.swift`); the shared capsules `Conduit/LAA/Design/LAAModelEffortPicker.swift`; the harness capsule and its marks `Conduit/LAA/Design/LAAHarness.swift`, `assets/laa/LAAAccent.xcassets/LAAPiMark.imageset/Contents.json`, `assets/laa/LAAAccent.xcassets/LAAAntigravityMark.imageset/Contents.json`, `assets/laa/LAAAccent.xcassets/LAAGeminiMark.imageset/Contents.json`, `docs/laa/HARNESS-ASSETS.md`; the UI fixture's Hermes stand-in `Conduit/LAA/Backgrounds/LAABackgroundUITestFixture.swift`
- The effort and model capsules' faces and their one-time motion when a value arrives: `Conduit/LAA/Design/LAACeremony.swift`, `Conduit/LAA/Design/LAAAppSelectionTokens.swift` (generated by `scripts/laa/gen-app-selection.py` from tokens.json `appSelection`), the marble tiles `assets/laa/LAAAccent.xcassets/LAAMarble-*.imageset/Contents.json`, `Conduit/LAA/Design/LAAEffortMark.swift`, `Conduit/LAA/Design/LAAModelMark.swift` (LAAModelMark, LAAModelMenu), `Conduit/LAA/Design/LAAModelEffortPicker.swift`; the provider marks `assets/laa/LAAAccent.xcassets/LAAClaudeMark.imageset/Contents.json` and `assets/laa/LAAAccent.xcassets/LAAOpenAIMark.imageset/Contents.json`
- The working orb (the live thought line, floating control and Work progress) and static Send glass: `Vendor/LAAKit/Sources/LAAKit/Orb/LAAParticleOrb.swift` (the kit drawing, shared with Campanula), `Conduit/LAA/Design/Orb/LAAOrb.swift` (LAAOrbView, LAAOrbState, preserved classic LAABurstOrbView), `Conduit/LAA/Design/Orb/LAAGlowingParticleBurstOrbView.swift` (60fps transparent MTKView host, default style), `Conduit/LAA/Design/Orb/LAAGlowingParticleBurst.metal` (borderless domain-warped boiling particle burst shader), `Conduit/LAA/Settings/LAAAppearanceSettings.swift` (LAAOrbStyle, LAAOrbStyleStore, LAAAppearanceOrbStyleRow), `Conduit/LAA/Chat/LAAChatPresentation.swift` (LAATypingDots, LAAChatTypingRow), `Conduit/Views/ChatView.swift` (ChatLiveTurnRows, StreamingBubble), `Conduit/LAA/Work/LAAWorkSessionParts.swift` (LAAWorkProgressLine), `Conduit/LAA/Design/LAAGlassActionButton.swift` (LAAGlassActionFace)
- Left-edge swipe back on a chat that hides the system Back: `Conduit/LAA/Design/LAAEdgeSwipeBack.swift`, applied in `Conduit/Views/V2/V2ConversationScreen.swift`
- Compact employee and group toolbar placement and routine display names: `Conduit/LAA/Staff/LAAEmployeeChatToolbar.swift`, `Conduit/LAA/Chat/LAAChatRoutines.swift`, `Conduit/Views/V2/V2ConversationScreen.swift`, `Conduit/Views/GroupChatView.swift`, `ConduitTests/LAACronReportDisplayTests.swift`
- Send's burst and the thinking label's one reveal: `Conduit/LAA/Design/LAASendEffect.swift` (LAASendEffect, LAASendThinkingLabel), its values and the strong selection's in `Conduit/LAA/Design/LAAEffectStyles.swift` (LAASendEffectStyle, LAASelectionStyle), played from `Conduit/Views/Components/ComposerBar.swift`; `ConduitTests/SendEffectTests.swift`
- Typed failure copy, live and saved: `Conduit/Services/StreamEventParser.swift`, `Conduit/Services/HermesClient.swift` (MessageNormalizer), `Conduit/LAA/Chat/LAAChatRuntime.swift`, `ConduitTests/LAAFailedTurnCopyTests.swift`
- The owner's stamps on replies (palette, stamp row, All Staff's three-button bar, Bridge store): `Conduit/LAA/Chat/LAAMessageStamps.swift`, `Conduit/Views/Components/MessageReactionViews.swift` (MessageReactionChips), `bridge/src/message-stamps.mjs`, `bridge/src/routes/message-stamps.mjs`, `ConduitTests/LAAMessageStampTests.swift`, `bridge/test/message-stamps.test.mjs`
- Visible message actions (コピー, 返信, 引用, リアクション, グッド, 読み上げ): `Conduit/LAA/Work/LAAWorkMessageActions.swift` (LAAMessageActionBar), `Conduit/Views/ChatView.swift` (UserBubble, AssistantBubble), `Conduit/Views/GroupChatView.swift` (GroupUserBubble's LAA row), `Conduit/LAA/Chat/LAAChatPresentation.swift` (LAAGroupMemberMessage)
- Selecting part of a message by a hold (Chat, rooms and Work): the upstream text surface `Conduit/Views/Components/SelectableTextView.swift` (SelectableTextViewHostView: drawn until touched, the real text view mounted for the touch) and `Conduit/Views/Components/MarkdownSelectionCoordinator.swift` (selections across blocks); no LAA code takes the hold; tests `ConduitTests/LAAChatDesignTests.swift` (testHoldOnAMessageBelongsToTheTextsOwnSelection, testSelectedPartOfAMessageCopiesOnlyThatPart), `ConduitUITests/LAAMessageHoldSelectUITests.swift`, `ConduitUITests/LAAWorkSessionUITests.swift` (testHoldOnAMessageSelectsItsText), `ConduitUITests/LAAChatSteerSendUITests.swift` (testLongPressOnTheOwnersBubbleSelectsItsText)
- Tests: `ConduitTests/LAAChatTranscriptTests.swift`, `ConduitTests/LAAChatReadingTests.swift`, `ConduitTests/LAAChatWorkingTests.swift`, `ConduitTests/LAAChatFileLinkTests.swift`, `ConduitTests/LAAChatStreamingTests.swift`, `ConduitTests/LAAChatDesignTests.swift`, `ConduitTests/LAACompactChatSnapshotTests.swift`, `ConduitUITests/LAAChatDesignUITests.swift`, `ConduitUITests/LAAChatComposerUITests.swift`, `ConduitTests/LAAChatPolishTests.swift`, `ConduitTests/ComposerFullEditorTests.swift`, `ConduitTests/LAAChatRuntimeTests.swift`, `ConduitTests/LAAModelEffortSelectionTests.swift`, `ConduitTests/LAAHarnessSelectionTests.swift`, `ConduitTests/LAAModelEffortSnapshotTests.swift`, `ConduitUITests/LAAChatRuntimeChipUITests.swift`, `ConduitTests/LAAOrbTests.swift`, `ConduitTests/LAAChatFastSnapshotTests.swift`, `ConduitTests/LAAStaffThinkingTests.swift`, `ConduitUITests/LAAStaffThinkingUITests.swift`

**Rulings**
- Employee Chat, its opening preview and Work Session share transcript rows: the owner's message uses a trailing soft bubble, while employee/agent prose sits directly on the background under the speaker line. They share 24 pt between turns and 12 pt within a turn, with Catalyst scaling. Group rooms keep their own renderer. Dates use conversation timestamps; existing attachment, draft and selection routes remain.
- Employee and group transcripts and composers use the shared horizontal margin. Compact snapshots render a 440-point viewport beside the Duo's rail and measure the trailing insets of the sent bubble, header and composer. Pushed compact chats reserve room for the native Back button and keep the system back gesture: hiding the system Back for LAA's turns the edge swipe off, so `laaEdgeSwipeBack` gives it back while the chat is pushed, never at the list itself (owner, 2026-11-12).
- The LAA transcript reserves the entire growing composer height, so an eight-line draft cannot expose message text behind the controls. Group placeholders use primary ink on photo glass.
- The employee and group composers take Work's follow-up form (owner, 2026-11-12): the field on top with its expand control at every height, empty or not; under it + at the start and Send (Stop while a turn runs) at the end, each Work's 36 pt glass that answers a 44 pt touch. Send keeps one colour before and after typing and is only disabled with nothing to send. Between them the employee composer shows Work's model and effort pickers with the model and effort Hermes reports for the chat's running agent (session.info, a resume's snapshot, a model change, /reasoning), never the profile's settings; the model capsule names the model whole, beginning with its maker (Claude Opus 5.5, Claude Mythos 5.2, GPT 6 Astra, DeepSeek V4.1 Flash; Monet · Dots' fixed GPT 6 Astra too), never cut or "…" (owner, 2026-11-14): when +, the capsules and Send do not fit one line, the model · effort · Fast capsules take their own line above + and Send (`LAAComposerControlsRow`) and wrap whole there if they must (`LAAWrapRow`); on the Claude subscription the model menu also offers Fable 5.2 and Mythos 5.2 ahead of the listed models, because the Claude CLI's picker that Hermes reads does not name them yet and Hermes switches to them by id (the owner, 2026-11-13); a value not reported for this chat reads 「不明」, so a chat just opened or an employee just switched to never shows the previous one's (owner, 2026-11-12). Each opens its own menu and changes this chat only (owner, 2026-11-12: Hermes keeps each chat's model, so changing the profile's default left an open chat on its old model): the model menu lists `model.options` for the chat's agent, minus what the Model sheet hides, and switches with session-scoped `config.set` (`--session`), Hermes' confirm_required asking first as in the Model sheet; the effort menu sends `setReasoningEffort`. The capsules change only when Hermes reports the change (the switch is read back through `model.options`); the profile's config.yaml is never written. With no chat yet, no gateway, a failed read (with 読み直す), one model only (Dots, the uncensored Monet) or a model without reasoning, the menu still opens and says why in a disabled row; a deferred switch says it lands when the reply finishes. Group rooms have no chip: their members run different models. Only the latest owner message shows its delivery state.
- Effort and model show their standing inside the Liquid Glass, never an outline (owner 2026-11-14: the violet wash and the rim lines were refused). A strong model or effort wears policy A 「大理石の脈」 (owner, 2026-11-15; Studio work 499ec898 rev 12, design review studio-glass passed 2026-11-15; replacing the same morning's drawn white veins, 「ただの線」): inside the glass, a thick glass body in the model's colour (Mythos violet, Astra blue, Fable orange; a strong effort under any other model the stone), three seamless marble tiles (cloud, main, hair: `LAAMarble-{cloud,main,hair}` template images in the app's accent asset catalog, tinted by the tone's ink and shifted by a hash of the name so two capsules differ), a light in the tone's light colour crossing the veins and a wide sheen moving with it, a still top gloss, a bottom depth and a 1 pt rim light at the top only, and a still glow outside (a layer shadow with its own path). Strength is I = model strength × step intensity: Mythos above Astra and Fable on the model capsule; XHigh below Max below Ultra Code on the effort capsule (denser tiles, brighter light), High and below and every model but Mythos, Astra and Fable plain Liquid Glass. The veins drop to 0.35 from the name's middle through the chevron (⌃⌄) and under it (design review 2026-11-15: a vein crossing the chevron read as 「◇–」). Every value (colours, vein opacities, label band and chevron span, light, sheen, glow, tile size and scale, speeds, the 420 ms front) is hq/design/tokens.json `appSelection`, generated into `Conduit/LAA/Design/LAAAppSelectionTokens.swift` by `scripts/laa/gen-app-selection.py`; Swift holds no look of its own and no screen has an exception value. The veins are rasterized still layers; only the band's and the sheen's positions move, as render-server animations at most 24 frames a second, so the app's main thread does no per-frame work. An applied strong value spreads the veins once from the leading end on the `state` curve within 420 ms with the light riding the front. Off screen, in the background, with Reduce Motion and in Low Power Mode the colour and veins stay with the light at rest (0.35); Reduce Transparency puts them on the opaque surface with the light still. Model names are never shortened, no effort carries a meter (owner, 2026-11-14) and the menu rows carry no standing figure. The marble is for these two capsules only.
- Gemini 4 Neon wears the model step too (2026-11-23, laa/gemini-models), between Mythos and plain glass: Astra's strength, scale and speed, in the house 青緑 taken only from `color.role` (accentFill and bg dark, selection and the dark accent light, the accent ink and glow, the surface and text light), so it reads apart from Mythos's violet without a new value. `scripts/laa/gen-app-selection.py` composes it until hq/design adds `appSelection.models.neon`, which then wins. Gemini 4 Hydrogen stays plain. The same capsule carries it in Work's session row, the new-session sheet, the task form and Chat's composer.
- Chat's model menu offers LAA's lineup only (owner, 2026-11-23: the latest of each tier; Fable left it and Mythos takes its part): Hermes lists every model its routes know and cannot be narrowed, so `LAAChatModelAllowList` keeps the models the Work catalog names (`/v1/session-options`, from the engine's catalog.json), compared without route prefix, JSON route, `[1m]`, date or effort suffix. The chat's running model always stays, so a chat on an old one carries on. The last lineup read is kept on the device; with none, Hermes' list shows unfiltered. Fable is no longer added to the Claude subscription, wears no model step, and its vein tone is gone; `scripts/laa/gen-app-selection.py` no longer reads `appSelection.models.fable`, so the tokens build with or without it.
- An execution-harness capsule leads the model and effort (owner, 2026-11-26, laa/harness-picker): the harness's own mark (Claude Code: Anthropic's Spark; Codex: OpenAI's Blossom; Pi: pi.dev's logo; Antigravity: Google's press-kit icon; Hermes and DSH publish no mark and get a neutral initial in a hairline ring; sources and terms in `docs/laa/HARNESS-ASSETS.md`), on the same 36 pt plain glass, mark only on the phone so the row keeps one line, mark and name on the Mac. Its menu is one level: a section per harness, headed by its name, holding only that harness's models, so harness and model are picked with one tap (a nested submenu at the composer did not open on iOS 27, 2026-11-26); a model row names its route under it where the harness has more than one or the route is metered. The model menu then lists only the running harness's models. Chat's harness is what runs the chat's Hermes provider (hq/logs/refuseless-route-20261126.md §1: `laa-agy` Antigravity, the Claude subscription plugin Claude Code, `laa-dsh` and Monet (uncensored) DSH, `custom:laa-muse` Muse, `custom:laa-dots` Dots, every other row, `openai-codex` included, Hermes itself), derived from `model.options` for this chat and switched with the same session-scoped `config.set`; a fixed runtime (Dots, Muse) has none. Work's is the harness the engine starts a profile on (`/v1/session-options` `harness`, from `laa-work provider ls`: codex's new sessions run on Pi) and, where Fast keeps a moved provider on its own (`fastHarness`), Codex, whose models start with Fast on; a running session shows the daemon's `harness`. Nothing is listed that the options or Hermes do not offer; API routes say `Metered` after the route (menu words in simple English, owner 2026-11-26) and are never a default; Muse and Dots are never offered as routes (retired from Hortensia's Chat, owner 2026-11-26 12:45). Claude Code and Pi on their API keys (`claude-api`, `pi-openai-api`) are offered by the Bridge only as manual profiles behind an exact manual Work entrance, marked `metered: true`, listed under their own harness, and a remembered metered choice is not restored as the next session's start. Identifiers: `<surface>.harness`, `<surface>.harness.<harness>`.
- Unified 5-group model picker (owner, 2026-11-29, laa/picker-unify): Work and Chat share one uniform row style from HQ `picker` (`/v1/session-options` `harnesses`, `models`, `billing`, `manual`) with official runtime marks on every group heading and official model marks on every row (including Google's official `LAAGeminiMark` on Gemini rows and DeepSeek's official `LAADeepSeekMark` whale on the DeepSeek runtime heading and both rows — no `"G"` or `"D"` badges anywhere): (1) Claude Code (`Opus 5.5`, `Mythos 5.2`, `Sonnet 5.5` — `Claude 定額`), (2) Antigravity（AI Ultra / Pro1–3） (`Gemini 4 Neon`, `Gemini 4 Hydrogen`, `Orchestrator（Neon＋Hydrogen）` — single group, Pro-first at start via `laa-agy-pool`, fixed per Session and displayed on Session rows and Mac pane headers via `session.account`), (3) Pi（API） (`Gemini 4 Neon`, `Gemini 4 Hydrogen` — `Gemini API（月上限¥15,000）`; `Opus 5.5`, `Mythos 5.2`, `Sonnet 5.5` — `Claude APIクレジット（12-13期限）`; manual opt-in only), (4) DeepSeek (`DeepSeek V4.1 Flash` — `OpenCode Go 定額 · DSH Worker`, non-metered; `DeepSeek V4.1 Flash Abliterated` — `Refuseless 従量 · DSH Orchestrator`, metered), (5) Devin（手動・12-08終了） (`SWE-2.1`, `SWE-2`). New Session and Linear Task defaults resolve through `LAAWorkModelSelection.initialDefaultProfile` (`opus-medium` or last non-DeepSeek, non-API choice; DeepSeek and API seats are never defaulted or remembered as `lastModel`). Mid-session cross-provider switching supports all 5 groups and all listed efforts including Medium (`bridge/src/sessions/model-switch.mjs` `CONTINUATION_EFFORTS`, `LAAWorkSessionControls.targetProfile`), and Session rows always show the observed running model and Antigravity account.
- Two rules hold with or without a lineup read (C2, 2026-11-23): GPT's `-900k` variants are never offered, even of the newest name, and an uncensored/abliterated model appears only in the uncensored Monet's chat. Ids are normalised only to compare; the pick sends Hermes' raw id (`claude-opus-5-5[1m]`). The running model always stays listed.
- Claude models carry Anthropic's Spark and OpenAI models OpenAI's Blossom, each the official file unmodified and uncoloured, used only to say whose model it is (owner, 2026-11-13; OpenAI's brand terms accepted for this use on the owner's behalf).
- Chat's working control names the wait. While a turn runs with no tool, an employee's chat says that employee's thinking word (`thinking` in hq/roles/roster.yaml, read through the Bridge's `GET /v1/staff` once per launch and on each return to the app, last good list kept in Application Support/LAAStaff/thinking.json): one pick per wait, base 7 : alt 3, held for the whole wait (a send always starts a new wait; a turn that reads idle for under 3 s and runs again is the same wait), picked again for the next. The transcript's typing row says the same held word (`LAAChatWorking.rowPhrase`); a chat with no words keeps the row's 考え中. A tool running says 作業中. A profile with no words (non-employee chats, Fermi and Iris until the owner decides, Monet（無検閲）) says `Thinking`; Work's session phases, the Watch's deferred-answer notice and a group room's header (`<name> · Thinking`) keep their words (owner, 2026-11-26, D-01, laa/staff-persona, replacing the same day's laa/fixes-1126 `Thinking` for every chat). The turn's Live Activity carries the same word in its attributes (`thinkingWord`), so the Lock Screen and Dynamic Island say it too; the Watch shows the activity's compact view, which has no words. VoiceOver reads the word without emoji or kaomoji (`LAASpokenWords`).
- Chat and Work share the thought line and floating working control. The first live work event can show the orb and a phrase; when an opt-in reasoning delta provides words, `LAAChatLiveThoughtRow` streams them in the same unframed muted line (`LAAThoughtLine(streams:)`). Idle and terminal notices do not start work. The floating control sits above the composer and opens current work/children; inline subagent group cards open the matching child's output.
- The floating working control is as wide as its content, centred (owner, 2026-11-27, D-21 C, laa/hortensia-ui-1127-c): thinking alone is the small capsule (orb, word, `0:42`); while agents run it grows, as one glass shape, into the large one: the word, the time and `Agents N` (`Agent 1`) on top, then up to three agent rows (▲ ● ○, name, model), most urgent first, and `+N` for the rest. A tap opens the agents list (one agent: that agent). Its words are English (`Open agent(s)`, `Jump to latest`; agent states Running, Decision, Waiting, Failed, Done); a leading `子｜` is dropped from agent names on screen only. The time and the count never truncate; text follows Dynamic Type up to accessibility2. The transcript's end room is the capsule's height for the agent count (`LAAWorkingControlMetrics.coverage(children:typeSize:)`, `LAAWorkingLayout`).
- Failed-turn copy uses structured failure fields or the saved typed display kind, not an English-text match; see LAA employee Chat runtime and turn diagnostics.
- 2026-12-13: Chat, rooms, Projects, Work and full editors use the same static native Send glass. Press feedback remains; there is no continuously rotating glint. Work status and the speaking orb are separate.
- Pressing Send in an employee chat plays one small blue burst from Send (BUS-452: the owner's reference clip at 24–25.5 seconds; owner 2026-11-15 11時: 「送信押した時の演出の色は、参考元と同じく色は蒼にして。後ちょっとでかくなりすぎたのでもう少し抑え目に」, replacing 10時's 「画面右下から大きく」 and the clip's 5.8–9 s): owner 2026-12-05 「送信ボタン押下時の青エフェクトも超強化」, boosted by fidelity in the same single blue, not by covering the screen): Send lights in the clip's blue (#3487F8, hue about 214°, light and dark alike), a tight luminous halo of that blue flashes on it, and two shockwave rings leave it (each a soft wide band under a crisp line, the line thinning as it grows so it lands as crisp as it left; up to 5.5 × Send), up to 52 small blue squares (4–20 pt, a 1 pt rim of the same blue lifted toward white on every other one, never the glass's tan; fainter the farther they land; launched from near Send so they fly faster) bleed from Send onto a 4 pt grid up to 260 × 200 pt (about seven times Send) up and to the left within the window, nearest first, over a soft radial light of the same blue up to 180 pt (no blur), then Send turns into a lit orb and every layer is gone within 780 ms (a hard ceiling of 1 s in `LAASendEffectStyle.maxDuration`), where the thinking row carries on. The burst draws on the window's own layer, so the composer and the transcript never clip it. Sending is not delayed and the composer's layout, hit targets and the scroll to the end are unchanged. Reduce Motion keeps only the tint; Low Power Mode keeps 14 squares; a second press replaces the burst; leaving the screen removes it. One send plays one burst (owner 2026-11-15 15時: a send with the keyboard up burst at Send's old place and again at Send's new one): the submission's id is the burst's request (repeated SwiftUI updates carrying the same request play nothing: `LAASendEffectView.receive`), the first Send to hear it within 0.25 s plays it and every other Send (the field's other layout, one that appears as the keyboard closes or the field shrinks) only notes it, and while it plays the burst stays on Send as Send moves (a display link for the burst's 780 ms, read from the presentation tree). Sending now into a running reply plays it too; Steer and Queue do not. Every value (origin, field, fan, grid, pane count, sizes and tint, light, timing and curve, colour) is `LAASendEffectStyle` in `Conduit/LAA/Design/LAAEffectStyles.swift`, beside the strong selection's `LAASelectionStyle`, so a new look changes only those numbers. The clip's field tilting away and blurring is not adopted (typing continues and the transcript keeps its place). LAA Voice's keyboard keeps its own smaller burst (memory limit) in the same blue (`KeyboardSurface.sendAccent`). The thought line does not mask a typeset word with separately positioned letters. Over a photo, only the owner's bubble can use the saved Liquid Glass choice; assistant text stays unframed.
- A hold on a message's text selects it in place, as in Safari and Notes (owner, 2026-11-16 07:00, replacing the same night's テキストを選択 sheet): the word under the finger is selected, its handles widen the range, and the system's edit menu copies only that part (with 引用, and Pin where the chat offers it). The owner's and the AI's messages alike, in employee chats, rooms and Work. There is no long-press menu, reaction strip or テキストを選択: what the menu had is the row under the message, in the row's small secondary-ink icons (owner, 2026-11-16 07:00): コピー (the whole message as written) and 返信 under both sides in Chat and rooms; under a reply also リアクション, whose small popover holds the same six reactions and ＋ (スタンプを追加, any one emoji), グッド (the 👍 Hermes keeps) and 読み上げ where a voice is available; Work keeps コピー, 引用 and グッド, as it has no reply or reactions. A double tap selects a word, a tap opens a link, scrolling stays the scroll view's. Text stays drawn until touched, so a long chat mounts no text views while scrolling. On the Mac the pointer drags a selection and ⌘C copies it; the right click is the text's own menu.
- The owner's stamps on staff replies (owner, 2026-12-04, feat/allstaff-reply-reactions-20261204: 「all staffで社員の返信に音声読みボタンとグッドマークは不要です。グッドマークはアイコンボタンを押したらその中に含まれるようにしていろんなアイコンをスタンプできるようにする」): in All Staff a staff reply's row is コピー, 返信 and リアクション only — no グッド and no 読み上げ; a 1:1 employee chat keeps both (`LAAStampSet.replyControls`). リアクション opens a palette of 👍 and the quick five, ＋ (any one emoji) and twelve more stamps, 44 pt cells; each cell toggles its stamp and the palette stays open, so several can be put on one reply, and the owner's are drawn selected (`selectionFill` and a 1 pt `accent` edge, an 8 pt corner on the chips, no pill). Under the reply the stamps sit in a row; the owner's own wear the same accent and a tap on one takes it off, inside a 44 pt touch area. Hermes keeps one reaction per author, so the owner's set lives on the Bridge (`GET /v1/message-stamps?profile=`, `PUT /v1/message-stamps/{profile}/{rowId}` with `{emoji,on,seed}`), keyed by the chat's profile and the row's `messages.id`, with a device copy in Application Support/LAA/message-stamps.json for offline and cold launch; the newest stamp is mirrored into Hermes' `message.react` so the agent still hears of it and older clients show one reaction. A row the Bridge has no record for shows Hermes' own user reaction (a 👍 from the old good button); its first toggle sends it as `seed`, so it carries over and a re-tap removes it. Without a paired Bridge, Hermes' one-reaction Tapback is used as before. Rooms and Work keep their bars.
- The reading register uses bundled Newsreader with Shippori Mincho for Japanese and fixed line boxes at each text size. UI controls and numerals keep the system register. The employee stream coalesces rendering commits at 50 ms, freezes finished Markdown blocks with stable IDs, and updates the live tail; this is not a provider-latency measurement.
- Link indicators are visual only and omitted from copied text. Employee Chat opens Drive references in the Drive tab; Work also opens supported workspace files through the existing Bridge file route (see LAA Work session presentation). Employee Chat's native message actions omit read-aloud on Mac Catalyst (HO-29); supported phone actions remain.
- In `#if LAA_BUILD` employee chats, group rooms, voice messages, and Work Sessions, deferred busy queueing (`送信待ち` / `順番待ち` / `Send After Turn`) is abolished (owner, 2026-11-29): `busyInputMode` defaults to `.interrupt`, `TurnState` with attachments routes to `.interrupt`, `GroupRoomComposer` stops an active turn and sends at once, `PendingComposerSendBubble` shows `送信中…`, and Bridge defaults/redirects busy sends to immediate interrupt + delivery (`delivery: "now"`) while preserving `pending_decision_requires_reply`. Staff chats show a compact Chat/Routines switch beside the employee name pill without `.ignoresSafeArea` top clipping, ordered chronologically in JST with Japanese `displayName` from `/v1/routines`.
- Group file references cannot currently be opened through the room's existing renderer. They remain visible as disabled items with an explanation rather than pretending to fetch them.
- Colab Pi models carry their own safety class (owner request, 2026-12-07, laa/colab-qwen4-std): Bridge publishes HQ's per-model `uncensored` (explicit `false` for the official standard Qwen 4 35B-A3B `laa-colab-open-llm-qwen4-std`), so its Session and Chat rows show 「Qwen 4 35B-A3B 通常版」 without the 無検閲 mark or accent, stay manual and public-only (`nonConfidential`), and sit apart from the uncensored Qwen 4 (`laa-colab-open-llm-qwen4`). The retired Colab Qwen 3.6 35B (`laa-colab-open-llm-qwen36`) and Qwen 3.5 122B (`laa-colab-open-llm-heavy`) never appear: HQ keeps them as history-only rows the Bridge skips, and `LAAModelFilter.isHiddenByPolicy` hides them if Hermes still lists them.

**Open gaps**
- Dynamic Type, VoiceOver and actual glass contrast need physical iPhone verification.

**Checked:** 2026-12-09, laa/venice-app-text-20261209 (the uncensored-provider check and the metered Work route list drop the retired provider; `LAAModelEffortSelectionTests` fixtures use a neutral hidden provider and the `laa-dsh` route; parse-checked, tests not run); 2026-12-07, laa/colab-qwen4-std (per-model standard/uncensored Colab rows and retired Qwen 3.6/3.5 hidden: `LAAModelEffortSelectionTests`, `LAAModelEffortSnapshotTests` fixtures, `bridge/test/session-options.test.mjs`, `bridge/test/picker-catalog.test.mjs`, `laa-app-gate pre hortensia`); 2026-12-04, feat/allstaff-reply-reactions-20261204 (All Staff staff replies without good and read aloud, multi-stamp palette and Bridge `/v1/message-stamps`: `LAAMessageStampTests`, `bridge/test/message-stamps.test.mjs`, `laa-app-gate pre hortensia`); 2026-11-29, laa/hortensia-forcesend-integrate (P0 immediate force-send across employee Chat, Group Chat, Voice message and Work + inline Chat/Routines switch & ordered Japanese routines list: `TurnStateTests`, `LAAChatProjectTests`, `GroupChatSessionSafetyTests`, `LAACronReportDisplayTests`, Bridge suite, `laa-app-gate pre hortensia`); 2026-11-29, laa/picker-unify (unified 5-group model picker, official `LAAGeminiMark` + `LAADeepSeekMark` runtime/row marks, Pi API seats, DeepSeek 2-row billing split, New Session non-DeepSeek/non-API default guard, mid-session Medium/cross-provider switch, Session row live model + Antigravity account: `LAAHarnessSelectionTests`, `bridge/test/picker-catalog.test.mjs`, `bridge/test/model-switch.test.mjs`, Bridge 1200/1200, `laa-design check` 0 errors, Mac narrow/wide before/after captures, `laa-app-gate pre hortensia`); 2026-11-27, laa/hortensia-ui-1127-c (working control sized by content, English copy, agent rows and `+N`: `LAAWorkingControlLayoutTests`, `LAAChatWorkingTests`, `LAAWorkingControlCaptureUITests` on LAA 16 Pro Max); 2026-11-27, laa/v2-design-polish (group rooms use the shared owner turn and `wash` bubble and inject the reading face like a 1:1 chat; links underlined instead of a trailing ›; a code block's Copy is an icon beside the code); 2026-11-26, laa/harness-picker (the execution-harness capsule in Chat and Work: `LAAHarnessSelectionTests`, Bridge `bridge/test/session-options.test.mjs`, snapshots light and dark); 2026-11-26, laa/fixes-1126 (working word Thinking in Chat and group headers; `LAAChatWorkingTests`, `LAAChatFastSnapshotTests`); 2026-11-26, laa/staff-persona (per-employee thinking word on the pill and the typing row, hold and re-pick, Live Activity word, spoken form; `LAAStaffThinkingTests`, `LAAStaffThinkingUITests`, `LAAChatWorkingTests`); 2026-11-25, laa/v2-chat (shared transcript, reading register, working control, inline children, native links, coalesced streaming and HO-29/30; source and fixture coverage); 2026-11-23, laa/c5-staff-models (Chat's model menu narrowed to the Work catalog's lineup, Fable and the older subscription rows gone, Mythos kept: `LAAModelEffortSelectionTests` with C2's real `model.options`, `LAAChatFastTests`, `LAAModelEffortSnapshotTests`, `LAAChatRuntimeChipUITests`); 2026-11-23, laa/gemini-models (Gemini 4 Neon's finish from the house colours; Chat headings Gemini, GPT API and Claude API for Hermes' `laa-agy`, `gpt-api` and `claude-api`, Gemini's Low to XHigh, Muse and Dots left to their own employees: `LAAModelEffortSelectionTests`, `LAAModelEffortSnapshotTests` with Neon and Hydrogen); 2026-11-16, laa/longpress-select (a hold selects the text in place: see the commit for the checks run); 2026-11-16, laa/text-select (part of a message: `LAAChatDesignTests` 13/13 with `testOnlyIPhoneGivesTheHoldToTheMessageMenu` and `testSelectedPartOfAMessageCopiesOnlyThatPart`, `LAAChatDesignUITests.testNativeMenuReplyReactionAndComposerScreenshots` and `LAAWorkSessionUITests.testMessageMenuOpensTheMessageForSelection` on LAA 16 Pro Max, light and dark; the Mac Catalyst dev build against the Work fixture: a drag selected 「メッセージ」 in a reply and ⌘C copied only that, the right click on the bubble listed コピー, テキストを選択, 引用, グッド, and the sheet copied 「S62M」 alone; Chat on the Mac not run, it needs a Hermes); 2026-11-15, laa/marble-app (policy A 「大理石の脈」 from tokens.json `appSelection` through the generated `Conduit/LAA/Design/LAAAppSelectionTokens.swift`, the label band over the chevron: the iOS Simulator Debug build on the MacBook; tests updated in `LAAModelEffortSelectionTests`, not run; Rulings, Code); 2026-11-15, laa/send-once (one burst per send at the Send that was pressed, following it as the keyboard closes or the field shrinks: `SendEffectTests.testOneSendPlaysOnceAndOnlyWhileFresh`, `testEachWayOfSendingShowsOneBurstThatStaysOnSend`; Hermes' failed-turn notice in Japanese: `LAAFailedTurnCopyTests`; Rulings, Code); 2026-11-15, laa/send-blue-now (the small blue burst against the clip's 24–25.5 s: `SendEffectTests` frames light and dark, bounds within 6 × Send, under 0.7 s, hue 214 ± 3°); 2026-11-15, laa/selection-style (Send's burst from the bottom right over a large part of the screen, its values in `LAASendEffectStyle`: `SendEffectTests` frames light and dark; each model's colour, wash, pattern and strength in `LAASelectionStyle`: `LAAModelEffortSelectionTests`, `LAAModelEffortSnapshotTests`; Rulings, Code); 2026-11-15, laa/final-marble (marble veins inside the glass by step instead of particles, Mythos's faint violet, the light drifting as a layer animation: `LAAModelEffortSelectionTests`, `LAAModelEffortSnapshotTests`, `LAAChatFastSnapshotTests` on `LAA 16 Pro Max`; Rulings, Code); 2026-11-14, laa/final-chat-visual (Send's burst as LAA Glass panes on a grid within 620 ms: `SendEffectTests` frames light and dark against master 4757e10a, `LAAChatSendScrollUITests`; Rulings, Code); 2026-11-14, laa/final-particles (whole model names with the maker, the capsules' own line in the composer, particles inside the glass by step, no effort meter: `LAAModelEffortSelectionTests`, `LAAModelEffortSnapshotTests`, `LAAChatFastSnapshotTests`, `LAAChatRuntimeChipUITests`, `LAAWorkTests`; Rulings); 2026-11-14, laa/chat-ceremony (standing as light and material inside the glass instead of the violet wash, one pass of light within 420 ms: `LAAModelEffortSelectionTests`, `LAAModelEffortSnapshotTests` compare boards and motion frames; Rulings); 2026-11-14, laa/chat-ceremony-luxe (standing as the rim's tan lines instead of colour, the one movement within 420 ms, rings in model menu rows: `LAAModelEffortSelectionTests`, `LAAChatPolishTests.testMenuRowsCarryRingsOfTheFinish`; Rulings); 2026-11-14, laa/chat-orb-particles (the particle orb in the typing row, under a streaming reply and on Work's progress line; Send's rim reflection; Code, Tests, Rulings); 2026-11-14, 9752a7a9 (effort and model faces and their one-time motion; the official Claude and OpenAI marks; the rank figure in model menu rows; Code, Rulings); 2026-11-13, laa/usage-credit-expiry (Fable 5.2 and Mythos 5.2 in the chat's model menu, the 1M route read as its model; LAAModelEffortSelectionTests); 2026-11-12, laa/model-effort-split (the composer's model and effort as two pickers that change the chat; see the commit for the checks run); 2026-11-12, worktree-agent-af8a4f32c5bd7c018 (Work's composer form, expand at every height, Send's fixed colour, edge swipe back; the model · effort chip); 2026-11-11, worktree-agent-a84bbfed81904bb50 (visible copy · 引用 · グッド under employee chat messages); 2026-11-09, laa/group-composer (the group room's composer in the same form); 2026-11-09, laa/chat-composer-dots-cron (Send at the end of the row under the field, no mic or voice button); 2026-11-02, laa/fixes (growing composer, group placeholder and compact headers); 2026-10-30, based on 7d23b3ca (LAA v2 chat; physical iPhone verification pending). 2026-11-26, a7648be3 (Wave 2 kit font and orb paths); 2026-10-30, based on 7d23b3ca (LAA v2 chat; physical iPhone verification pending).


## LAA message senders and the owner's identity

**Siblings:** employee chat (1:1) · group rooms · Work session detail · Settings' owner icon · the Mac windows of the same screens · the Bridge's owner avatar · the upstream App Store build (unchanged)

**Code**
- Shared sender rows, run rule and role label: `Conduit/LAA/Owner/LAAMessageSender.swift`
- Model faces for AI speakers without a mascot: `Conduit/LAA/Design/LAAModelMark.swift`
- Owner picture (cache, upload, removal, initial fallback): `Conduit/LAA/Owner/LAAOwnerAvatarStore.swift`, `Conduit/LAA/Settings/LAAOwnerAvatarSettingsCard.swift`, `Conduit/Views/AuxiliaryViews.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`
- The owner's own words as sent: `Conduit/Views/Components/MarkdownText.swift` (`OwnerVerbatimText`), `ConduitTests/MarkdownReferenceLinkTests.swift`, `bridge/src/sessions/service.mjs` (message, prompt and resume text kept untrimmed), `docs/laa/BRIDGE.md`
- Rows: `Conduit/Views/ChatView.swift` (UserBubble, AssistantBubble), `Conduit/Views/GroupChatView.swift` (GroupUserBubble, GroupMemberBubble), `Conduit/LAA/Work/LAAWorkMessageRow.swift`, `Conduit/LAA/Work/LAAWorkSessionDetail.swift`, `Conduit/LAA/Chats/LAAEmployeeChatOpening.swift`, `Conduit/LAA/Chat/LAAChatPresentation.swift` (group member rows)
- Bridge: `bridge/src/routes/owner-profile.mjs`, `bridge/src/routes/index.mjs`
- Tests: `bridge/test/owner-profile.test.mjs`, `ConduitTests/LAAOwnerIdentityTests.swift`, `ConduitTests/LAACompactChatSnapshotTests.swift`, `ConduitUITests/LAAOwnerIdentityUITests.swift`, `ConduitUITests/LAAOwnerShotsUITests.swift`

**Rulings**
- Every conversation names its speakers the same way (owner, 2026-11-09): a 30 pt picture beside the bubble and the name above it, once per run of the same speaker's messages. AI speakers lead on the left; the owner trails on the right as "LAA" with a small square "Administration" label, which no other speaker carries. VoiceOver reads the owner's header as "LAA、Administration". The bubble starts at its own side's edge under the picture, not indented under the name, and leaves 44 points free on the other speaker's side, up to 620 points wide; Work's session drops its own 85% column, so its turns use the same width as Chat's (owner, 2026-11-11: the content sat too far toward the middle).
- The owner's messages read exactly as sent (owner, 2026-11-28: 改行や空行を含むメッセージは送ったとおりに表示する): `OwnerVerbatimText` keeps every line break, blank line and inner space, reads nothing as Markdown, and trims only the whole message's outer whitespace; web addresses (and Work's Mac paths) stay tappable. It draws the owner's bubble in employee chat, its opening preview, group rooms, Work's transcript, a held follow-up and a steer. The Bridge stores and forwards a Work message, prompt and resume text untrimmed. The AI's replies stay Markdown. Not yet routed: Campanula (Voice), Triteleia (Journal), Astrantia (Studio's Monet chat), Primula and Console.
- The owner's picture lives on the Mac (`GET/PUT/DELETE /v1/owner/avatar`: sessions scopes, JPEG or PNG up to 512 KB, 0600, atomic replace, ETag and 304). The app uploads a centre-cropped 256 px JPEG, keeps the last fetched copy for when the Mac is out of reach, and falls back to the initial "L" on the own-bubble colour. A 404 means removed everywhere, so the cached copy goes too.
- In Work the AI is the session's model ("Opus 5.5") with the model's own face (owner, 2026-11-11: a face per model, with some play): Claude's clay disc with a spark whose rays follow the family (Haiku 5, Mythos 7, Fable 9, Opus 12, Sonnet 14), GPT's graphite disc with the body its name names (Sol sun, Terra earth, Luna moon, Astra star), DeepSeek's blue whale, Gemini's sparkle, Grok's slash; an unknown model keeps the neutral sparkle. Flat colours, no gradient or shadow. The same face leads the session's heading pill and its model pill. The Bridge's session names no employee, and the app does not guess one. When sessions carry an employee, the employee's mascot replaces it. Tool calls stay out of the transcript.

**Open gaps**
- The picture is fetched on launch, re-pairing and return to the foreground; a change on another device shows after that, not live.
- Physical iPhone and Mac checks: choosing and removing a photo, the same face on all three devices, VoiceOver and Dynamic Type on the headers.

**Checked:** 2026-11-28, master at 0329bc9bc (owner-verbatim text from c23eac1f5 and 99e2c92be: `MarkdownReferenceLinkTests` and `bridge/test/paseo-daemon.test.mjs` as those commits left them; the Bridge suite 1199/1199 on the integration branch; the app not built or driven here); 2026-11-27, laa/v2-design-polish (a group room's owner row is `LAATranscriptOwnerTurn`, as in a 1:1 chat); 2026-11-24, laa/lab-uifix (BUS-504: shared owner name/role accessibility element restored; timestamp and visual layout retained, Settings and Bridge unchanged); 2026-11-11, worktree-agent-a84bbfed81904bb50 (model faces in Work's transcript, heading and model pill); 2026-11-11, laa/chat-intro-width on 3b6a6892 (bubble width and edge in Chat, groups, the opening chat and Work's session); 2026-11-09, laa/owner-identity based on 2f72a5f5 (sender rows in Chat, groups and Work; owner icon on the Bridge).

## LAA Work session presentation

**Siblings:** Chat's shared transcript, working control, file-link parsing and model/effort pickers · Chat's "Load earlier messages" (`TranscriptBackfillControl`, `PersistedTranscriptPagination.pageSize`) · Mac Work panes and project management · session explanations and `docs/laa/BRIDGE.md` · Work sessions and projects · session detail and model verification · Bridge session options, PATCH and project files · the HQ delegation wrapper (mode and fast) · upstream chats

**Code**
- Follow-up field, message actions and the model menu: `Conduit/LAA/Work/LAAWorkComposer.swift`, `Conduit/LAA/Work/LAAWorkImageAttachment.swift`, `Conduit/LAA/Work/LAAWorkMessageForm.swift`, `Conduit/LAA/Work/LAAWorkMessageActions.swift`, `Conduit/LAA/Work/LAAWorkMessageRow.swift`, `Conduit/LAA/Work/LAAWorkSessionParts.swift`, `Conduit/LAA/Design/LAAEffortMark.swift`, `Conduit/LAA/Design/LAAModelMark.swift`, `Conduit/LAA/Design/LAAModelEffortPicker.swift`, `Conduit/LAA/Design/LAAGlassActionButton.swift`, `assets/laa/LAAAccent.xcassets/LAADeepSeekMark.imageset/Contents.json`, `Conduit/LAA/Work/LAAWorkPaneViews.swift`, `scripts/laa/work-ui-fixture.mjs`, `ConduitUITests/LAAChatPolishUITests.swift`, `ConduitUITests/LAAWorkSessionUITests.swift`, `ConduitUITests/LAASessionModelDisplayUITests.swift`
- Sessions and projects: `Conduit/LAA/Work/LAAWorkSessionsSection.swift`, `Conduit/LAA/Work/LAAWorkArchivePrompt.swift`, `Conduit/LAA/Work/LAAWorkDesktop.swift`, `Conduit/LAA/Work/LAAWorkStatusMark.swift`, `Conduit/LAA/Work/LAAWorkSessionLauncher.swift`, `Conduit/LAA/Work/LAAWorkSessionSubmission.swift`, `ConduitTests/LAAWorkSessionSubmissionTests.swift`, `Conduit/LAA/Work/LAAWorkModelSelection.swift`, `Conduit/LAA/Work/LAAWorkSessionControls.swift`, `Conduit/LAA/Work/LAAWorkProjectsSection.swift`, `Conduit/LAA/Work/LAAWorkSessionDetail.swift`, `Conduit/LAA/Work/LAAWorkProject.swift`, `Conduit/LAA/Work/LAAWorkModels.swift`, `Conduit/LAA/Work/LAAWorkTranscriptPages.swift`, `Conduit/Views/Components/TranscriptBackfillControl.swift`, `Conduit/LAA/Work/LAAWorkSessionProjectMove.swift`, `Conduit/LAA/Work/LAAWorkInitialInstruction.swift`
- Project requirements and progress (list rows, detail page, owner's requirement changes, fixture): `Conduit/LAA/Work/LAAWorkProjectRequirements.swift`, `Conduit/LAA/Work/LAAWorkProjectOverview.swift`, `Conduit/LAA/Work/LAAWorkProjectHome.swift`, `Conduit/LAA/Work/LAAWorkProjectFixtureView.swift`, `Conduit/LAA/Work/LAAWorkCopy.swift`, `bridge/src/routes/projects.mjs`, `bridge/src/routes/project-requirements.mjs`, `Conduit/LAA/Work/LAAWorkRequirementDetail.swift`, `ConduitTests/LAAWorkProjectRequirementTests.swift`, `ConduitTests/LAAWorkProjectSnapshotTests.swift`
- Name and first instruction sheet: `Conduit/LAA/Work/LAAWorkInitialInstruction.swift`, `Conduit/LAA/Work/LAAWorkSessionDetail.swift`, `Conduit/LAA/Work/LAAWorkPaneViews.swift`, `bridge/src/sessions/service.mjs` (initialInstruction), `bridge/src/routes/sessions.mjs`, `bridge/test/sessions.test.mjs`, `bridge/test/first-prompt.test.mjs`, `ConduitUITests/LAAWorkSessionUITests.swift`
- Directory, decisions, images and notifications: `bridge/src/sessions/daemon.mjs`, `bridge/src/sessions/images.mjs`, `bridge/src/sessions/local-images.mjs`, `bridge/src/sessions/history.mjs`, `bridge/src/notify/index.mjs`, `bridge/src/notify/deliver.py`, `Conduit/LAA/Work/LAAWorkSessionCache.swift`, `Conduit/LAA/Work/LAAWorkSessionDecision.swift`, `Conduit/LAA/Work/LAAWorkSessionImage.swift`, `bridge/test/paseo-daemon.test.mjs`, `ConduitUITests/LAAPaseoUITests.swift`, `scripts/laa/paseo-ui-fixture.mjs`
- Session question free answer (the same card on iPhone and Mac Catalyst): `Conduit/LAA/Studio/LAAStudioCreate.swift` (`studioInputField`), `ConduitUITests/LAATaskRunUITests.swift`, `ConduitUITests/LAALabCaptureUITests.swift`
- Work transcript, working control and child placement: `Conduit/LAA/Design/Transcript/LAATranscript.swift`, `Conduit/LAA/Design/Transcript/LAAWorkingControl.swift`, `Conduit/LAA/Design/Transcript/LAASubagentGroup.swift`, `Conduit/LAA/Work/LAAWorkChildren.swift`
- Transcript polling: `Conduit/LAA/Work/LAAWorkTranscriptPoll.swift`, `ConduitTests/LAAWorkTranscriptPollTests.swift`
- Files and pictures a reply names on the Mac: `Conduit/LAA/Work/LAAWorkFiles.swift` (the Bridge read as a data URL and the link opener), `Conduit/LAA/Design/Transcript/LAAFileLinks.swift`, `Conduit/LAA/Design/Transcript/LAAFileOpener.swift`, `Conduit/LAA/Work/LAAWorkMessageRow.swift`, `Conduit/Views/Components/MarkdownText.swift` and `Conduit/Views/Components/HTMLPreviewBlock.swift` (the chat's `MEDIA:` cards and `::preview` pages, unchanged), `Conduit/Views/Components/MediaPreviewPresenter.swift`, `bridge/src/sessions/owner-files.mjs`, `bridge/src/sessions/local-images.mjs`, `bridge/test/owner-files.test.mjs`, `ConduitTests/LAAWorkFilesTests.swift`
- Continuations and defaults: `bridge/src/sessions/model-switch.mjs`, `bridge/src/sessions/entrance-profiles.mjs`, `bridge/test/model-switch.test.mjs`, `bridge/test/entrance-profiles.test.mjs`, `bridge/test/work-switch-catalog.test.mjs`, `ConduitTests/LAAWorkContinuationTests.swift`
- Bridge: `bridge/src/sessions/service.mjs`, `bridge/src/sessions/options.mjs`, `bridge/src/sessions/availability.mjs`, `bridge/src/sessions/model-log.mjs`, `bridge/test/model-log.test.mjs`, `bridge/test/paseo-daemon.test.mjs`, `bridge/src/routes/sessions.mjs`, `bridge/src/routes/projects.mjs`
- Routines: `bridge/src/routes/routines.mjs`, `bridge/test/routines.test.mjs`
- Tests: `ConduitTests/LAAWorkTests.swift`, `ConduitTests/LAAWorkSessionCacheStoreTests.swift`, `ConduitTests/LAAWorkSessionCachePerformanceTests.swift`, `bridge/src/routes/etag.mjs`, `bridge/test/etag-sync.test.mjs`, `bridge/test/sessions.test.mjs`, `bridge/test/session-options.test.mjs`
- Failed starts: unresolved launch requests retain their original IDs, keys and text without blocking independent new requests; only an explicit retry reconciles that original request. A busy delegation store keeps its distinct reason and releases the HTTP reservation for the same-key retry. `ConduitUITests/LAAPaseoUITests.swift` covers repeated failures followed by new work; the draft and Bridge tests cover restart persistence.

**Rulings**
- Only running Sessions are 実行中 (owner, 2026-11-23, BUS-508: seven waiting children read as Sessions at
  work). The phone's and the Mac's Session lists and a project's Sessions open with one line, 「実行中 N ·
  判断待ち N · 待機 N」, each with its rows' mark; 実行中 always shows, even at 0. A project's Sessions
  heading carries no bare total, and a project row says 「実行中 2」 rather than a lone number beside the
  requirements' 9 / 13. The Bridge's `sessionCounts` adds `running`, `awaitingDecision` and `waiting`;
  an older Bridge's counts fall back to the compact rows. A waiting row's mark is 待機 (an open check),
  not 完了.
- Tapping the session name (the iPhone heading pill, the Mac pane heading) opens 「名前と最初の指示」: the session name and the instruction the session was created with, each selectable and with its own Copy (owner, 2026-11-15). The Bridge saves the exact prompt in the session record (`initialInstruction`, source `Bridge`) when it creates the session; a session started elsewhere in Work takes Work's first-turn receipt or the provider transcript. It is read from `GET /v1/sessions/:id/initial-instruction` (`data.instruction`), never in the session payload. Older sessions are not backfilled: without a saved value the sheet shows what the history yields, else 記録なし.
- New sessions always start in /Users/laa; the launcher offers no worktree choice. The normal list is scoped to LAA-root sessions, their children and existing favourites, with children nested under parents (owner, 2026-11-03). The app sends `mode: bypass` by default; the Bridge treats a missing mode as `default`.
- Work no longer offers Muse or Dots (2026-11-23, laa/gemini-models: Work has no Muse CLI, and Dots did not answer a live turn in 300 s); no Chat menu offers them either (their employees left Chat on 2026-11-26). A provider that cannot run now stays in the model menu with its reason. The app preserves the Bridge's `available`, `unavailableReason` and `usageNote` and disables unavailable choices in launch and in-session menus. A choice that cannot run cannot start or switch a Work Session; the Bridge rejects creation before delegation and switching before handoff, without fallback or prompt transmission. A retry of an existing Session still reconciles its record. Requested and observed provider/model remain separate.
- Work's model menu (2026-11-23, laa/gemini-models) adds Gemini 4 Neon and Gemini 4 Hydrogen under 「Gemini」 (provider `antigravity`: the Google AI Pro subscription, Sub2→Sub3→Sub4; a manual profile named by HQ `dispatch.manual_profiles` or a manual Work entrance, never the default) and the GPT API under 「GPT API」 (provider `hermes-openai-api`, wire `openai-api:<model>`, Hermes' provider name; `openai:` would resolve to the ChatGPT plan, label 「（API）」, a paid route offered only from a manual entrance, like Claude API). A model switch into either Hermes API route asks for `dont_ask`; Antigravity keeps its catalog mode.
- Model, effort and Fast come from the HQ model table through `/v1/session-options`; saved model favourites live on the device. The model bar is the only Liquid Glass control on the sheet: the model and the effort as the shared two capsules, then Fast and the star, all 36 pt. The model menu lists the table's models by provider, with 確認なしで実行 at its end; the effort menu, the chosen model's efforts. Another model keeps the effort when it has it, else High, else the nearest (`LAAEffort.carried`). What is saved and sent is still the profile id (owner, 2026-11-12).
- Rows show name, project, model and relative time; a separate top section contains pinned conversation trees. A swipe from right to left offers pin/unpin and a swipe from left to right offers archive (restore in the archive). A short swipe opens the button and leaves it to be chosen; only a full swipe the finger really made chooses it, and a quick flick opens it instead (`LAAWorkSwipe`). Archiving a session or a project, from a swipe, the context menu or the Mac's menus, always asks first and only confirmation archives; the request starts after the confirmation sheet closes. Restoring does not ask. A refused archive (409 `session_running`: a session in the tree is still at work) changes nothing, keeps the row and says why in an alert, not in the one-line banner (owner, 2026-11-13; `LAAWorkArchivePrompt`). Paseo workspace pins promote matching rows to favourites without clearing existing local favourites on an absent or failed pin read. LAA pin changes mirror to the same non-home workspace; a failed write restores the row and reports an error. Home and delegation-only sessions keep local favourites.
- Rows lead with the session's mark (完了 a filled teal check, エラー a filled red mark; see LAA Work tab) and set the name and the model · time line at the detail screens' body and secondary sizes (16/13 pt, scaled), not 17 pt semibold (owner, 2026-11-11).
- Work includes the existing AI Usage view. Routines form a day tree by part of the day and clock on iPhone, and the Mac groups them the same way (LAA Work tab); an unknown time is labelled, and persistent/manual services are separated from scheduled deliveries.
- The device displays protected cached lists/history before refreshing. Interruption cancels the active turn while retaining the conversation. Running instructions use stable daemon message IDs and steering; question/tool replies bind the pending hash and a five-minute server ticket. Images are bounded to four and 4 MiB. IME-safe editing, the full editor and existing dictation service are reused.
- Session questions keep the free-answer field beside the choices; it shares Studio's wash/rule input styling with a secondary-ink placeholder. The decision board, reply route and accessibility identifier are unchanged.
- Turn completion (off by default), questions, approvals and errors use the installed Hermes encrypted notification plugin. Durable dedupe and an outbox survive Bridge restart; tapping a verified notification routes its complete LAA URL.
- The session name follows the agent's own Paseo rename unless the owner renamed it.
- The detail uses separate model and effort menus, shared with Chat, the launcher and project defaults. The model menu groups `switchProfiles` (the exact active/manual Work-entrance subset of HQ choices, separate from launch profiles and automatic defaults) across providers when `capabilities.providerSwitch` is true; an older Bridge keeps the same-provider menu. Same-provider changes retain Paseo’s `setAgentModel`. An explicit `{provider,model,effort}` PATCH across providers creates a continuation in the same native workspace and with the same native parent, at High or above with Bypass and Fast off. The logical conversation, owner name/pin, project, children, refs, decisions and linked Linear records retain their IDs. The handoff includes a protected transcript snapshot path, the original purpose, and source-labelled excerpts for decisions/changes/checks/remaining work from the complete transcript, beyond the recent-turn tail. No credentials or provider profiles are copied. The source is archived alone only after exact runtime and first-answer readback; failures restore it, and unresolved cleanup remains visible and blocks sends until recovered. Active turns, queued sends, pending decisions and active descendants (including children of retired delegates) refuse switching. `modelLog` and the provider/model/effort in `ownerChanged` distinguish the owner’s action from a provider fallback. History links the retired and current agents without exposing the internal handoff message. The stop control remains the shared glass circle.
- A project’s `defaultProfile` is an optional, versioned HQ profile ID in the Bridge project state file. Project management offers model and effort separately, protects edits with ETag and preserves this field in durable drafts and conflict comparison. Choosing a project in the launcher applies its default, ahead of the device’s last choice; an explicit later model choice wins. Creating through the API can omit `profile` when the project has a valid default. An unavailable default is refused rather than substituted.
- The follow-up field can always get more room: its top edge drags taller (up to 360 pt; a double tap returns it to following the text) and the full editor is offered at one line too (owner, 2026-11-11: it could not be enlarged).
- Under each message: コピー and 引用 for both sides, グッド for the AI's. 引用 appends a Markdown quote (up to 400 characters) after the draft and focuses the field. グッド is kept on the device (`laa.work.likes.v1`, newest 500): the Bridge has no feedback route, so it is not sent to the model. A hold on the text selects part of it in place, with the system's Copy (see LAA v2 chat presentation); there is no long-press menu.
- Project files are stored on the Mac and passed to sessions as paths; the phone never sees the path.
- A project carries the owner's requirements and the items the AI added, each In progress・Decision・Not started・Done (Japanese until 2026-11-26), plus Monet's progress note (owner, 2026-11-23: opening a project must show at a glance what is done and what is under way). The list row (phone and Mac) is a ruled row on the paper whose bottom rule is the canon meter's track (rule 1, line 2 accent to done/total, dot 6 at the tip; owner, 2026-12-06: 「projectsはメーター表示がないとみにくい」; hortensia-refresh SPEC § B): the name, then baseline-aligned a quiet check when complete, done/total and the percent (only a finished project reads 100; a started one never reads 0). 0 of N puts the dot at the start; a project without requirements keeps the rule only, with no dot, numbers or words. The meter arrives once when the list first shows rows (not on scroll or re-read; Reduce Motion places it). Running and decision marks stay in the VoiceOver label, which adds the percent. The detail leads with the meter (`Done 3 / 7`) and Monet's note folded to three lines, then the requirements grouped In progress→Decision→Not started→Done, each group a heading with its mark, English name, count and a chevron that opens and closes it; Decision and In progress start open, the rest folded (the first group opens when neither exists). Each requirement is one line (`LAAWorkRequirementName.short`: the title to its first line break or 。！？) with its mark; selecting it opens its own page (`LAAWorkRequirementDetail`: full title, state, 補足, AI追加 or 社長の要件, `Updated M/d HH:mm`, linked Sessions, withdraw). Nothing of that page is drawn in the list (owner, 2026-11-26: the opened project was too dense). Then its sessions (children indented, archived ones behind a toggle), instructions and files. The owner only adds a requirement (source `owner`), changes a state from the mark's menu and withdraws one (asked first); each is a versioned write (If-Match, Idempotency-Key). Both the list and the detail re-read every five seconds while shown, on the phone and the Mac; the detail keeps its last reading on the device and shows it with the time when the Mac is out of reach. Every new field is optional: an older Bridge shows the project without requirements and says the Mac needs updating.
- Every AI message names its model with its face, progress notes included (owner, 2026-11-12); a run of replies does not fold the header. Paseo's timeline carries no model per message, so the Bridge keeps spans of consecutive observations (`modelLog`, `bridge/src/sessions/model-log.mjs`) and names a reply only when its timestamp lies inside one. Older replies, gaps and the turn before an unrequested switch (Paseo refreshes Claude's runtime model only at a turn's start) get the provider's name and face ("Claude"), never the session's current model. Paseo maps Claude's reported model onto its own list, and a version that list does not know loses its minor part ("claude-fable-5-2" came back as "claude-fable-5", read as an unrequested switch that blanked a night of replies, owner 2026-11-13); the observation and the applied-model check use the unmapped `runtimeInfo.extra.runtimeModel` when it is the mapped ID plus a minor version (`runningModel`, `bridge/src/sessions/daemon.mjs`).
- Every Session is started inside a project (owner, 2026-11-23): the new-session sheet starts in the project it was opened from, else the last one opened or used, else asks and keeps 開始 off; it can create a project on the spot (the existing editor). `POST /v1/sessions` always carries `projectId`. 「プロジェクトを変更」 (`PATCH /v1/sessions/{id}` with `projectId` alone) is in the row menu on iPhone and Mac and in the detail's 名前と最初の指示 on iPhone; an older Bridge's refusal says to update the Mac.
- New-session and project/task catalogs read local HQ choices without waiting for provider discovery (`catalogOnly=true`); Work shares this catalog for a minute and coalesces concurrent loads. Refresh preserves an explicit profile. Named manual dispatch profiles expose Max/XHigh/Ultra Code without changing automatic defaults; Provider effort discovery coalesces requests, serves the prior value during refresh and backs off failures.
- The effort is its own glass capsule beside the model's; neither name is ever cut, and the model's reads whole with its maker ("Claude Opus 5.5"; owner, 2026-11-14). When a row is too narrow for both, the effort moves whole to the next line (`LAAWrapRow`). No effort carries a meter; XHigh and above, Fable, Astra and Mythos hold marble veins in the glass and spread them once when applied (LAA Chat entry); Reduce Motion and Low Power Mode keep them still. The menu's and the launcher's effort rows give XHigh, Max and Ultra Code a subtitle. The daemon's current effort is always listed, checked, even when the HQ table does not offer it for the model (Mythos at XHigh); it is shown, not offered. A running session's effort menu offers what Paseo lists for the running model (`efforts` in `/v1/session-options`, from `listProviderModels`, cached a minute; `LAAWorkSessionStyle.offeredEfforts`), not the model table's profiles: those name what a new session may start with, and left Fable and Mythos at High only, also after switching away from Mythos (owner, 2026-11-13). The profiles stand in when Paseo lists nothing for the model.
- A request that differs from what runs reads "依頼 Fable 5.2 → 実行 Opus 4.8" at the top of the conversation, in the model menu and on the Mac pane heading, with a plum ▲ on the pill; when the Bridge saw the switch itself (`modelChange`, not the owner's), it adds when.
- While a turn runs, the transcript ends with one fixed-height line: the working orb (22 pt, the same as the chats'; the owner's reference, 2026-11-14, in place of the `brain` symbol) and "thinking...", or two arrows meeting and "Compacting..." when the conversation page says `compacting` (owner, 2026-11-12; English as the owner chose). Tool rows are no longer listed.
- Model and effort are the shared `LAAModelEffortPickers` (two 36 pt capsules of the same height, padding and chevron, identifiers `<surface>.model` and `<surface>.effort`, read by VoiceOver as 「モデル」 and 「推論」; an unknown value reads 不明), in the session row, the new-session sheet, the task form and Chat's composer; and attach, stop and Send are the shared `LAAGlassActionButton` (36 pt glass, 44 pt touch). Send keeps the colour it had before anything was typed; when it cannot send it is only disabled (owner, 2026-11-12). The list row, the heading and the pill name a model the same way ("Mythos 5.2"); only a model with no readable name shows its id. In a row too narrow for the whole name the pill shows the face and the effort only, never a cut name (owner, 2026-11-12; a fixed layout, not ViewThatFits, which kept the screen from settling after a send).
- DeepSeek's face is the official whale (`LAADeepSeekMark`, vector, template-rendered in #4D6BFE) on a near-white disc, the same size and inset as the other faces (owner, 2026-11-12).
- Chat (including All Staff) and Work open on the latest 40 rows. After layout, one optional background read adds up to 80 older rows without enlarging the initial read or polls. It yields to interaction; manual paging stays available on failure. In Work, the Chat's own "Load earlier messages" control at the top of the transcript loads the page before the oldest one shown; the page is held on the message that was at the top, and nothing pulls it back to the end until the owner returns there. Loaded pages stay above the latest page as it refreshes; a history rewritten under them (410 `cursor_expired`, or no overlap) starts again at the latest page. The device remembers only the latest page. `GET /v1/sessions/:id/conversation` takes `limit` (1–500) and `before` (a message id) and then adds `hasOlder`; without `limit` it returns the whole conversation as before, so an older app or Bridge keeps working. A sent follow-up is matched by the message it was sent after, not by a count (owner, 2026-11-15: the Chat's gradual loading, brought to Work).
- The shared transcript uses a soft owner bubble, unframed agent turns and inline child groups when a batch can be matched to a message. The floating control above the composer provides current work/child navigation. After the owner sends, the transcript returns to its end, queued and with pictures too; an arriving reply leaves the reading position alone (owner, 2026-11-12).
- Session detail restores its device-scoped transcript cache. The five-second heartbeat backs off on unavailable reads (nominal 10, 20, 40, then at most 60 seconds, with jitter). A new event or user refresh can bypass the delay; 401, 403, 404 and 410 stop automatic reads, and a successful read restores the five-second cadence.
- Work's snapshots (session lists, a session's detail and history, decisions, project snapshots, skills) are one protected file per device and target in `Application Support/Work/session-cache-v2/` (SHA-256 of `device:target`, excluded from backup), held in memory and written off the main thread, coalesced per file, only when the bytes change; files not written for 14 days go on first use. They never enter the Work draft store: on first use the cache removes that store's `laa-session-cache-v1` entries in one write and changes nothing else; an unreadable store is left alone (D-16, 2026-11-27: the whole multi-MB store was rewritten on the main actor for every changed poll; `LAAWorkSessionCacheStore`, `ComposerDraftStore.removeDrafts(where:)`).
- A picture in the transcript, the owner's or the AI's, is a thumbnail 240 pt tall (under the owner's 280 pt cap), its width from its proportions up to 300 pt, a wider one cropped at the sides; the placeholder has the same height, so loading does not move the transcript (owner, 2026-11-12).
- What a reply names on the Mac can be seen (owner, 2026-11-15, BUS-468): a picture (a Markdown image of a Mac path or a `file://` URL, a `::preview` of a picture) is one of the message's thumbnails above, read by the Bridge from Paseo's attachment folder or the owner's home; a `::preview` of an HTML page draws in place and of another file (PDF) is its file card, as in Chat; recognized file links, code spans and bare paths open natively: Drive in the Drive tab, Markdown as a document, code with line numbers at the referenced line, HTML in the page viewer and other supported files in Quick Look. A relative path is resolved against the session directory when available. These are read through `GET /v1/sessions/:id/files` (`sessions:read`), which serves only an ordinary single-link file of at most 16 MiB under the home folder, never through a symlink out of it, and refuses where secrets live (`.ssh`, `.config`, `.git`, the home's Library with the Keychains, the Bridge's state, `*.env`, keys, credentials). A file outside reads 「ファイルを開けません」. The owner's own messages get the links but no media cards. Copy keeps the text as written.
- Attached pictures show as thumbnails above the field; a tap opens them over the whole screen and only the small × removes one. Pictures in the transcript open the same viewer. A follow-up this device sent stays in the transcript, with its pictures and 順番待ち while the Bridge holds it, until Paseo's history has it. HO-37: a running or review-ready session admits send-now (`delivery: "now"`); the Send menu can explicitly queue instead. A decision-waiting session queues even on the primary send (`delivery: "queue"`), without interrupting. A stopped session offers a text-only continuation; an unconfirmed stop or unknown phase asks for a state check, and an existing successor is opened instead of starting another. The Bridge writes the message to the session's queue before interrupting, with the Stop button's confirmed cancel (the session stays resumable), and drains the queue oldest first, so an unconfirmed interruption leaves it held (順番待ち) and a retry with the same message id is not delivered twice. A request without the field still waits, as before (owner, 2026-11-15).
- A follow-up the Bridge holds or could not deliver is a row of its own under the transcript (owner, 2026-11-28, BUS-575; `LAAWorkHeldMessageRow`, drawn from `queue.items`): queued reads 順番待ち, queued while the Work engine is down (`reason: engine_unreachable`, 202 `queued`) says the engine is not answering and it goes out on recovery, failed says it could not be sent. A failed row offers Resend (the same `messageId`, `delivery: "queue"`, a fresh idempotency key; the Bridge returns it to the queue and keeps the pictures staged with its first send) and both offer Withdraw to Draft (`DELETE /v1/sessions/:id/queue/:messageId`: 409 `queue_delivering` for the head being sent, 409 `message_sent`, 404 unknown). The withdrawn text goes into the field only when the draft is empty, else it is a copyable card. An echo whose text equals a held row is not drawn twice. While the engine is down the Session lists keep their last rows with 「Workエンジンが応答していません。一覧は最後に確認できた状態です。」 (`engine.available: false`). An older Bridge leaves every field absent and the old behaviour stands.
- Work Send's accessibility target stays on its 44 pt circle above the keyboard, including when a cached conversation reopens. Under the 2026-11-29 P0 force-send update (laa/hortensia-forcesend-integrate), Send After Turn and `送信待ち`/`順番待ち` are removed (`Readiness.queue` removed, `LAAWorkMessageForm` and `LAAWorkSessionDetail` resend send `delivery: "now"`), Bridge `bridge/src/sessions/service.mjs`, `bridge/src/sessions/daemon.mjs` and `bridge/src/sessions/adapter.mjs` immediately cancel active turns + poll + pass `interrupt: true` while keeping `pending_decision_requires_reply` protected, and internal requirement flows (`bridge/src/flow/wire.mjs` `{ ...input, flow: true }`, `bridge/src/flow/runners.mjs` `delivery: "now"`) resolve internal subscription profiles such as `neon-medium` via `choices.retainedProfile` without exposing them in the manual Picker.
- Selecting several lines of a Session reply copies every line (owner, 2026-12-11: 「Sessionのチャット内容を複数行選択してコピーしようとすると、2行目が消える」). The Session transcript joins consecutive prose blocks into one text view (`LAAWorkTranscriptSelection.joinsProseRuns`, `markdownJoinsProseRuns`) and mounts `MarkdownSelectionChromeRoot`, so a selection that still crosses views (a code block, a table) keeps the coordinator's Copy pill and handles, as in Chat and group rooms; on iPhone and Mac Catalyst alike.

**Open gaps**
- Cross-provider app changes and the new Swift tests have syntax checks only; the required storage safety line prevented Xcode build and UI execution. Parent owns Bridge activation and app delivery.
- A reply in the turn where a provider switched models by itself shows the provider only; the exact model of that turn is not recorded by Paseo.
- A reply already being written when the owner switches models is stamped a few seconds into the new model's span and takes its name.
- The new-session sheet still offers Mythos at High only (the model table's profiles); another effort is chosen after the session starts.
- Archiving remains Bridge-side. A pin removed directly in Paseo does not clear an existing local favourite; use LAA to remove that favourite. Pictures the owner attached in Paseo itself are absent from the daemon projected timeline; a reply's pictures and the owner's from LAA are displayed. A reply's pictures sit under its text, not where the text named them. Native conversation branch/rewind, terminal and execution configuration are outside this replacement.
- End-to-end push delivery, physical-device dictation/IME and the one-second presentation target still require the parent’s device check.

- An unconfirmed launch (「開始結果は未確認」 in the new-session sheet, iPhone and Mac) offers 「確認・同じ依頼を再試行」 and 「破棄」. 破棄 removes only the local record: nothing is sent and a session the Bridge holds stays in its list. Opening the sheet looks each one up by `requestId` (archived sessions included): a recorded launch clears quietly, an unreadable record or one past the 6-day repeat window that the Bridge never recorded is dropped, and a failed lookup keeps it (owner report, 2026-12-07).

**Checked:** 2026-12-12, laa/rolling-history-20261212 (bounded recent history and manual paging: `LAAWorkTests.testWorkRecentHistoryStaysBoundedAndYieldsToExplicitPaging`); 2026-12-11, laa/harness-master-final-20261210 (multi-line copy in a Session reply kept only one line: the Session transcript now joins prose runs and mounts `MarkdownSelectionChromeRoot` as Chat does; `LAAWorkSelectionCopyTests`; iOS build-for-testing); 2026-12-09, laa/venice-app-text-20261209 (the retired DSH route left the model sections, the initial-default exclusions and this entry; parse-checked, tests not run); 2026-12-08, laa/session-stability-20261208 (a manual start retry re-runs a network-failed read-only check at 0/1.2/3 s before giving up and reads with a 35 s, classified timeout; the Bridge answers a `requestId` lookup without a directory sync; `LAAWorkSessionSubmissionTests` three new cases, `bridge/test/session-sync-storm.test.mjs`); 2026-12-06, laa/ui-refresh-integration (laa/ui-refresh-projects 56cf6ad6d: Projects row meter on iPhone and Mac; `LAAWorkProjectSnapshotTests` `testProjectRowsShareTheirHeight`, `LAAWorkProjectRequirementTests` `testRowPercentAndSpokenProgress`, Mac fixture captures light/dark, `laa-app-gate pre hortensia`); 2026-11-29, laa/hortensia-forcesend-integrate (P0 immediate force-send across Work/Bridge/laa-work/personal_agent_bridge + Option A internal `{ flow: true }` profile resolution + `/v1/routines` `displayName` and `?staff=` filter: Bridge suite 1204/1204, `laa-work` suite 154/154, `laa-app-gate pre hortensia`); 2026-11-28, master at 0329bc9bc (held and failed follow-ups, Resend and Withdraw to Draft, the engine-down list line, from 4925d5b8a, bb23b4eba and 99e2c92be; a Resend no longer restages pictures: `bridge/test/paseo-daemon.test.mjs` 'a resend of a held follow-up keeps the pictures staged with its first send'; the app parse-checked only, not built or driven); 2026-11-27, laa/d16-work-cache on c8702e73f (snapshots in their own files, legacy store entries removed in one write: `LAAWorkSessionCacheStoreTests`, `LAAWorkSessionCachePerformanceTests` run on a macOS host against the cache and draft store sources; the app build and device not run here); 2026-11-27, laa/hortensia-ui-1127-c (Work's working control shares Chat's content-width capsule with agent rows; its end room follows the agent count; `LAAWorkingControlLayoutTests`); 2026-11-27, laa/v2-design-polish (the empty-conversation line only for an idle session, not while it runs or waits on a decision); 2026-11-26, laa/v2-ambient (merge with laa/fixes-1126: one-line rows kept, Monet's verification note moved to the requirement page `laa.work.requirement.verification`); 2026-11-26, laa/fixes-1126 (Project: status groups with chevrons, one-line requirements and the requirement page; disclosure words to icons or English across Work and Drive; `LAAWorkProjectRequirementTests`, `LAAWorkProjectSnapshotTests`); 2026-11-26, laa/v2-next (session question uses the Studio input styling; reply behavior and identifier unchanged); 2026-11-26, laa/harness-picker (the harness capsule in the new-session sheet and a running session's row, the Bridge's `harness`/`fastHarness` and the session's `harness`); 2026-11-26, laa/duet (Dots' fixed composer runtime removed with its chat; Muse and Dots still offered to no Chat; `LAAModelEffortSelectionTests`); 2026-11-25, laa/v2-chat (shared transcript, file links, readiness and bounded poll backoff checked against source and unit coverage); 2026-11-23, laa/stopgap-20261123 (BUS-508: 「実行中 N · 判断待ち N · 待機 N」 on the Mac Sessions list from the fixture, waiting rows marked 待機 not 完了; `LAAStopgapTests`, `LAAWorkTests`, `LAAWorkProjectRequirementTests`, `LAASessionModelDisplayUITests` (testSessionsListTellsRunningFromWaiting); `bridge/test/projects.test.mjs`); 2026-11-23, laa/c5-staff-models (a new Session starts inside a project, last opened else chosen, and moves with 「プロジェクトを変更」: `LAAStaffPlacementTests`, `LAAPaseoUITests.testANewSessionNeedsAProjectAndASessionCanMove`, one disposable Session on the real Bridge); 2026-11-23, laa/d1-project-screen (project requirements, progress note and session marks in Work › Projects on the phone and the Mac; the detail re-read with If-None-Match (304 when unchanged), session rows re-read only when it changed, the first 200 shown with 「続きを読む」, archived rows read only when opened, totals from `sessionCounts`: `LAAWorkProjectRequirementTests`, `LAAWorkProjectSnapshotTests` light and dark at 440 × 956 pt including 200 sessions, `LAAWorkTests`, `LAAWorkDesktopTests`; the fixture drawn on LAA 16 Pro Max and the Mac dev build; the real Bridge not driven: the simulator is not paired with it); 2026-11-23, laa/gemini-models (Gemini and GPT API in Work's menu, Muse and Dots removed: bridge session-options and the whole Bridge suite, `LAAModelEffortSelectionTests`); 2026-11-15, laa/bus468-work-media (pictures, `::preview` and file links in a reply: `bridge/test/owner-files.test.mjs` and the whole Bridge suite, `LAAWorkFilesTests`; the running app not driven); 2026-11-15, laa/dots-muse-availability (Dots and Muse kept in the model menu with the reason they cannot run; availability.mjs, session-options, model-switch and delegation tests); 2026-11-15, laa/release-1930 (laa/work-first-instruction: the session name copyable beside the first instruction; the four first-instruction Bridge test files (sessions, first-prompt, model-switch, paseo-daemon; laa/work-older-pages: latest page first and "Load earlier messages" in Work: `bridge/test/paseo-daemon.test.mjs` conversation pages test, `LAAWorkTests.testTranscriptPagesKeepLoadedOlderPagesUnderRefreshes`, `LAAWorkTests.testSentEchoLeavesOnceTheHistoryHasTheMessage`; generic iOS Simulator build on the MacBook; the running app not yet driven) pass, 102 tests; iOS Simulator build on the MacBook; `LAAWorkSessionUITests.testTitleOpensInitialInstructionAndCopies` extended, not run); 2026-11-15, laa/send-blue-now (Send delivers now and queues only when chosen: `bridge/test/paseo-daemon.test.mjs` send-now and unconfirmed-interruption tests, 937 Bridge tests pass; `LAAWorkTests.testFollowUpDeliversNowByDefaultAndQueuesOnlyWhenChosen`); 2026-11-15, laa/final-marble (marble veins in the shared capsules instead of particles: `LAAModelEffortSnapshotTests`); 2026-11-14, laa/final-particles (whole model names in the shared capsules, the effort wrapping whole, no effort meter on the capsule, the menu rows or the Mac pane; `LAAWorkTests`, `LAAModelEffortSnapshotTests`); 2026-11-14, laa/chat-ui-next (the Mac session list re-reads every five seconds like the phone's, so a row no longer keeps an old state, model and time: found on the real Bridge, where a row stayed 実行中 on the old model for eight minutes after a provider change; compiled in the `LAAOrbTests` run on `LAA 16 Pro Max`, the Mac window itself not yet driven. The turns before a provider change are read from the snapshot taken at the change, because the daemon returns an archived agent's timeline empty: `bridge/test/model-switch.test.mjs`, 830 Bridge tests pass, and the live conversation showed its earlier turns again); 2026-11-14, master after 70b5fa08 (a provider change is refused, and not offered, for a session that asks before acting, so the continuation never widens its permissions: `bridge/test/model-switch.test.mjs`, 826 Bridge tests pass); 2026-11-14, laa/work-cross-provider: all 825 Bridge tests pass, including separate catalog/default checks, continuation/default/rollback/child guards; real isolated-service Claude→GPT→Claude and GPT→DSH→GPT context readback, and changed project default applied to a new real GPT conversation; running Bridge/Paseo not restarted. iOS/Mac build and UI checks unexecuted.  2026-11-14, laa/chat-ceremony-luxe (the effort capsule's rim lines replace the gilt tint: Rulings); 2026-11-14, laa/chat-orb-particles (the progress line's mark is the working orb; Rulings); 2026-11-13, laa/archive-swipe (a short swipe opens 「アーカイブ」, archiving asks first, a refused archive keeps its row and says why: `LAAWorkSwipeTests`, `LAAWorkArchiveUITests` against `scripts/laa/work-ui-fixture.mjs`); 2026-11-13, laa/usage-credit-expiry (the unmapped running model: `bridge/test/model-log.test.mjs`, Bridge suite 789 pass, the three affected stored logs compared with Claude Code's own records; a running session's efforts from Paseo: `bridge/test/session-options.test.mjs`, `LAAWorkTests.testARunningSessionOffersTheEffortsPaseoListsForItsModel`); 2026-11-12, laa/model-effort-split (model and effort as two pickers in the session row and the new-session sheet; see the commit for the checks run); 2026-11-12, worktree-agent-a4dbc87bb9712dec4 (the pill drops a name that does not fit; nothing freezes after a send; shared model · effort chip and glass action buttons, DeepSeek whale, return to the end on send, fixed-height picture thumbnails, list model names; per-reply model names from the Bridge's model log, the effort beside the model with the XHigh/Max gilt, the request → running line, thinking.../Compacting..., picture thumbnails and viewer, sent follow-ups shown until delivered; Bridge tests pass); 2026-11-11, worktree-agent-a84bbfed81904bb50 (model menu and Bridge model PATCH, 36 pt stop, resizable follow-up field, copy · 引用 · グッド; Bridge tests pass); 2026-11-11, worktree-agent-aa67fa8ebdbcc3c60 (row marks and sizes, the Sessions pulldown, routines by part of the day); 2026-11-03, LAA scope, left-swipe pins, Usage and destination groups; Bridge 556/556 passed and the live daemon returned 18 workspaces including six pins; installed-device acceptance pending.  2026-11-02, based on integrate-1102 6344beda plus the Paseo replacement changes. Bridge 425/425 passed; the parent owns the consolidated iOS build, related unit/UI tests and physical iPhone verification.
## LAA Today and calendar widget

**Siblings:** Plan (internal key `today`, `laa.today.*`, `laa://today/...`) 4-internal-tab shell (`予定 / 支払い / ルーティン / 目標`) · CollectUI Liquid Glass Google Calendar (`D / W / M / Y` + Agenda) · Payments modular slot · Routine modular slot · Goals modular slot (owner plan SSoT) · small next-event widget · calendar notifications and deep links · Drive's shared Google connection · Brain entry point.

**Code**
- Plan 4-tab shell, tab copy (`LAACopy.tabTitle(.today)`), section routing and layout clearance: `Conduit/LAA/LAACopy.swift`, `Conduit/LAA/Today/LAATodaySection.swift`, `Conduit/LAA/Today/LAATodayView.swift`.
- Overlap packing, piecewise time scale and the OKLCH palette and slot mapping of Schedule D and Routine D (`#if LAA_BUILD`, Foundation only): `Conduit/LAA/Today/LAATodayOverlapPacking.swift`; host test `scripts/laa/test-today-timeline.swift`; dense capture fixture `scripts/laa/today-ui-fixture.mjs`.
- CollectUI Liquid Glass calendar header, floating mode dock, timeline/week/month/year/agenda views and layout engine: `Conduit/LAA/Today/LAACalendarModes.swift`, `Conduit/LAA/Today/LAATodayCalendar.swift`, `Conduit/LAA/Today/LAATodayTimelineLayout.swift`, `Conduit/LAA/Today/LAATodayCalendarGlassViews.swift`, `Conduit/LAA/Today/LAACalendarDetail.swift`, `Conduit/LAA/Today/LAACalendarEditor.swift`.
- Payments (`支払い`, `fup_b7accf1be938`): `Conduit/LAA/Today/Payments/LAATodayPaymentsModels.swift`, `Conduit/LAA/Today/Payments/LAATodayPaymentsSlot.swift`, `ConduitTests/LAATodayPaymentsTests.swift`, `bridge/src/payments.mjs`, `bridge/src/routes/payments.mjs`, `bridge/test/payments.test.mjs`.
- Custom Routine (`ルーティン`, `fup_454d2876fd52`): `Conduit/LAA/Today/Routine/LAATodayRoutineModels.swift`, `Conduit/LAA/Today/Routine/LAATodayRoutineSlot.swift`, `ConduitTests/LAATodayRoutineTests.swift`, `bridge/src/owner-routines.mjs`, `bridge/src/routes/owner-routines.mjs`, `bridge/test/owner-routines.test.mjs`.
- Goals (`目標`, `fup_75f517321672`): `Conduit/LAA/Today/Goals/LAATodayGoalsModels.swift`, `Conduit/LAA/Today/Goals/LAATodayGoalsTimelineLayout.swift`, `Conduit/LAA/Today/Goals/LAATodayGoalsSlot.swift`, `ConduitTests/LAATodayGoalsTests.swift`, `scripts/laa/test-goals-timeline.swift`, `scripts/laa/goals-ui-fixture.mjs`, `bridge/src/owner-goals.mjs`, `bridge/src/routes/owner-goals.mjs`, `bridge/src/cli-goals.mjs`, `bridge/test/owner-goals.test.mjs`.
- Mac Catalyst 4-tab shell and agenda beside Day/Week/Month/Year detail canvas (`LAATodayMonthLayout`), Schedule D / Routine D in a responsive 62% timeline column (`LAATodayDesktopView.timelineColumnWidth`): `Conduit/LAA/Today/LAATodayDesktop.swift`, `Conduit/LAA/Mac/LAADesktopLayout.swift`; tests: `ConduitTests/LAATodayCalendarTests.swift`, `ConduitTests/LAAMacCatalystTests.swift`, `ConduitTests/LAADesignTokensTests.swift`, `ConduitUITests/LAATodayUITests.swift`, `ConduitUITests/LAAWorkDesktopUITests.swift`.
- Protected pairing-specific metadata: `Conduit/LAA/Google/LAAGoogleCache.swift`.
- Widget snapshot: `Shared/Widgets/LAACalendarSnapshot.swift`, `ConduitWidgets/LAA/LAANextEventWidget.swift`.
- Bridge: `bridge/src/google/connection.mjs`, `bridge/src/calendar/`, `bridge/src/routes/calendar.mjs`, `bridge/test/calendar.test.mjs`, `bridge/test/google.test.mjs`.
- Navigation: `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Today/LAAWorkHub.swift`.

**Rulings**
- The tab the owner sees is named `Plan` (`LAACopy.tabTitle(.today)`; owner board decision 2026-12-06 「Todayタブの新しい名前: Plan（計画）」). The internal `LAATab.today` raw value `"today"`, the `laa.today.*` accessibility identifiers, `laa://today/...` links, AppIntent keys, `LAACopy.Today.todayBadge` / `jumpToToday` and `scripts/laa/brand-copy.json` stay unchanged.
- Schedule Day (`D`) and Routine Day (`D`) share `LAATodayOverlapPacking` (owner, 2026-12-06: overlapping items must all show): at most 2 columns on the iPhone and 3 on the Mac, a cluster wraps into rows, and the time axis stretches locally (marked with `[` rails) so every block keeps at least 44 pt height and 150 pt width on a 440 pt canvas, with no hidden item and a deterministic order (start, longer first, sort key, id). Routine Day maps each item's existing `period` to 8 fixed OKLCH slots (`s1`…`s8`; unknown labels by trimmed NFC FNV-1a-32) without a Bridge schema change; Schedule Day harmonises the Google calendar colours in OKLCH. Both draw a 3 pt left bar, an opaque tint over the theme `surface`, radius 4, and cues besides colour (category or calendar label first, tabular `HH:mm–HH:mm`, state icons, dashed Draft, check circles), a Now line under the blocks with a ⌀6 dot, a wrapped non-scrolling All Day strip and an Anytime strip after the axis (`docs/laa/DESIGN.md`, HQ DESIGN.md exception `timeline-category`).
- Plan › Goals is one vertical axis from Now (hortensia-refresh SPEC § E) laid out by pure civil-day arithmetic (`LAATodayGoalsTimelineLayout`: integer days from strict `YYYY-MM-DD`, no `Date <=`/`>=`): Monthly Target with the canon thin meter on top, pinned Short/Mid/Long jump chips (`laa.today.goals.horizon.<raw>`), an Overdue zone above Now, the Now marker, non-linear Short (monthly) / Mid (quarterly) / Long (yearly, empty ticks merged as `first–last`) tinted gutter bands (`timeline-category`), goal entries with status shapes, milestone meters and nodes, an iPhone-only Next milestone line, an Anytime strip (no or malformed date) and a folded Done group. The Mac uses `LAAMacListDetail(listWidth: 520)` with the detail on the right and canon ⌀18 milestone circles. `LAATodayGoalsStore`, the `/v1/owner-goals` contract, `baseRevision` conflicts, read-only handling and the create, edit, delete and profit-target flows are unchanged.
- Plan (internal `today`) hosts 4 internal tabs (`予定`, `支払い`, `ルーティン`, `目標`) in `LAATodaySection`, replacing the legacy standalone Habit segment cleanly (owner, 2026-12-04; 4th `Goals` tab added owner 2026-12-05, `fup_75f517321672`). Payments (`LAATodayPaymentsSlot`), Custom Routine (`LAATodayRoutineSlot`), and Goals (`LAATodayGoalsSlot`) own isolated state and view boundaries synced over Bridge single sources of truth (owner plan + sidecar).
- Calendar reads require opt-in `calendar:read`; creating, editing and deleting require separate opt-in `calendar:write`. Both remain outside default enrollment. The app confirms writes and attendee notifications; edits/deletes use Google etags and Bridge idempotency. Expanded recurring instances and whole-series edits are separate operations.
- Calendar list supplies colours, access roles, selection and Google default reminders. Read ranges (`fetchRange`) cover at most 42 days (Day/Week fetch the containing 7-day week so the week strip stays populated; Month/Year fetch 42 days); date-only end dates remain exclusive, including newly created all-day events across DST. Malformed events are skipped individually with a visible count. Opaque event and calendar IDs are strictly encoded before requests; imported IDs containing `@`, `#`, `+` and `_` retain their exact value. Details include location/map, meeting link, attendees, notes and attachments. The widget retains its one-hour freshness limit and is refreshed only for a range containing today.
- Google credentials use one runtime helper and in-memory token for Drive and Calendar. The helper format is unchanged; OAuth tokens never reach the phone, URLs or logs. Consent and device grants remain operator actions.
- Plan › 予定 opens on CollectUI-crafted Day timeline (`D`) with a single cohesive Liquid Glass top calendar card (large date, today indicator/jump, 7-day week strip with event dots) and a floating Liquid Glass mode dock (`[Agenda | Calendar] [D W M Y] [Today]`) in `.safeAreaInset(edge: .bottom)` cleanly above `LAAGlassTabBar` so schedule items never obscure or collide with the bottom tab bar.
- On Mac Catalyst (`laaDesktop` only) Plan places the 3-tab switcher, Liquid Glass calendar header, mode dock and selected-day agenda in a persistent left column and the selected event or spacious Day Timeline / Week Matrix / 42-day Month Grid (`LAATodayMonthLayout`) / 12-Month Year Overview in the right detail pane. Selecting an event does not push; Close/Esc returns to the calendar canvas.
- Saved metadata appears before network refresh; an error keeps the saved view visibly stale. Unpairing clears the displayed calendar and widget snapshot. Notification polling is opt-in (`LAA_GOOGLE_REMINDERS_ENABLED=1`) and calls the shared `notifyOwner`; the previous 24 hours of undelivered popup reminders are caught up after startup/recovery using persisted delivery dedupe. Google email reminders remain with Google. Links use `laa://today/events/<eventID>?calendar=<calendarID>`, `laa://today/payments`, and `laa://today/routine`.
- On the iPhone, Plan's header chrome (title row, section selector, calendar header card) uses the shared `LAASpacing.horizontal` inset like every other tab's `LAATabHeaderRow`, so the title does not shift when switching tabs; only the SPEC § D views (Schedule Day and Routine) widen to the 24 pt margin at 430 pt and wider (`LAATodayView.phoneHorizontalMargin`). Payments, Goals and the Week/Month/Year/Agenda views keep the shared inset under the header.

**Open gaps**
- Real Google reads/writes, notification delivery/tap, WidgetKit timing and physical iPhone visual confirmation depend on live pairing.

**Checked:** 2026-12-10, laa/plan-header-inset-20261210 (iPhone Plan header chrome on the shared inset; generic iOS build in `laa-app-gate pre hortensia`); 2026-12-06, laa/ui-refresh-integration (laa/ui-refresh-today ee34da9f4: the tab reads Plan, shared packing engine and OKLCH colours for Schedule D and Routine D, `scripts/laa/test-today-timeline.swift` incl. 'overlap 5@same-start' and 'overlap 12 mixed', dense Mac light/dark captures; laa/ui-refresh-goals 4e8af6023: Goals chronological timeline, `scripts/laa/test-goals-timeline.swift`, Mac light/dark captures; `laa-app-gate pre hortensia` on each branch and on the integration candidate); 2026-12-05, master (Today › 支払い icon calendar & ledger/personal separation `fup_b7accf1be938`, Today › ルーティン Alstroemeria owner habits sync & daily checkoffs `fup_454d2876fd52`, Doc folder sort by updated date `fup_37cffec9f50f`, Astrantia & Drive 3-tab unified shell + cognitive-load taxonomy `fup_394c2714c0d7`); 2026-12-04, laa/today-shell-calendar-glass-20261204 (Today refactored to 3 internal tabs 予定/支払い/ルーティン, standalone Habit tab removed, CollectUI Liquid Glass calendar header + D/W/M/Y/Agenda views + non-overlapping floating mode dock implemented for iPhone and Mac); 2026-11-29, laa/mac-month-grid; 2026-11-28, laa/v2-design-residual; 2026-11-27, laa/v2-design-textmax; 2026-11-11, worktree-agent-a582bebf107764004; 2026-11-02, based on a2726666 (laa/google).

## LAA Mac desktop shell

**Siblings:** the iPhone's five-tab shell (`LAAAppShell`) · every section screen the columns reuse · widget, notification and daily-note links · the in-call bar and the Usage sheet · Settings and sign-in · the Bridge connection line · the Mac menu bar and keyboard · window geometry and full screen

**Code**
- Shell, sidebar, commands and window: `Conduit/LAA/Mac/LAAMacShell.swift`, `Conduit/LAA/Mac/LAAMacSidebar.swift`, `Conduit/LAA/Mac/LAAMacSection.swift`, `Conduit/LAA/Mac/LAAMacCommands.swift`, `Conduit/LAA/Mac/LAAMacWindow.swift`, `Conduit/LAA/Mac/LAADesktopLayout.swift`
- Chat in two columns: `Conduit/LAA/Mac/LAAMacChatsSection.swift`, `Conduit/LAA/Chats/LAAChatsContent.swift`, `Conduit/LAA/Chats/LAAChatsModel.swift`, `Conduit/LAA/Chats/LAAChatsView.swift`, `Conduit/Views/V2/V2ConversationScreen.swift`
- Entry points: `Conduit/ConduitApp.swift` (window and `.commands`), `Conduit/Views/RootView.swift` (`shellSurface`; the phase the window appears in)
- Screenshots: `scripts/laa/mac-screens.sh`, `Conduit/LAA/Mac/LAAMacWindow.swift` (DEBUG `-laa-mac-snapshot`)
- Tests: `ConduitTests/LAAMacCatalystTests.swift`, `ConduitUITests/LAAMacShellUITests.swift`

**Rulings**
- Catalyst keeps "Scale Interface to Match iPad": one UIKit point is drawn at about 0.77 Mac points, so the desktop sizes are divided by that (1280×820 becomes 1662×1065). Optimize for Mac is not switched on (the parent, 2026-11-03).
- The Mac window is a `NavigationSplitView` — sidebar of Chat, Work (carrying the pending decision badge from `laa.work.decisionCount`, capped at `99+`, matching the phone's tab bar), Today, Brain, Studio, Drive and Usage (each with its `⌘1`–`⌘7` tooltip), with the Mac's Bridge connection state (status shapes `●` / `○` / `▲` paired with semantic colour, matching the settings card) and Settings beneath — beside a detail column each section fills. The phone keeps its `TabView` unchanged. Sections branch on `laaDesktop`, never on the size class, because the shell hands the reused iPhone screens a compact size class inside the columns.
- The window opens at 1280×820 Mac points, keeps a 900×600 minimum and has no maximum below the display: full screen and Split View work. The earlier 623-point content cap, the compact size class at the root and the `.contentSize` resizability are gone.
- Selecting a chat row switches the detail column; it never pushes. An employee's row is selected at once and the column shows the opening screen until the chat lands. The selected row keeps `LAAColor.selectionFill` behind `LAAColor.link` (the same pair as the sidebar), not the system accent fill, and a room's row is marked instead of a person's while a room is open. The conversation fills the detail column, as beside the list on an iPad: its backdrop and bar span the column, and its transcript and composer keep to the chat's readable column (`readableChatColumn`), which widens with the window and steps its text up (2026-11-09, the owner: the Mac chat read as a phone-sized panel; it had been capped at `LAADesktopMetrics.readingWidth`).
- The window hands AppState the phase it appears in when that is already `.active`. A Catalyst window comes up active and stays active behind other apps, so `onChange(of: scenePhase)` never reported it: `widgetForegroundReady` stayed false and every employee row, widget and notification link waited on the opening screen until the launch's 30-second timeout. The phone passes through inactive at launch and on every return, so it never waited (2026-11-09, the owner's Mac mini: employee chats did not open on 2611082145 or 2611090159).
- The menu bar carries Go (⌘1–⌘6), View (Toggle Sidebar ⌃⌘S, ⌘R, Close Chat), Edit (Quick Search ⌘K, Search ⌘F), File (New Chat/Section ⌘N or Plan ⇧⌘N, Close ⌘W, Close All ⌥⌘W), and Settings (⌘,). `View.laaMacSectionCommands(_:enabled:)` publishes `focusedSceneValue(\.laaMacSectionCommands)` from a conditional zero-sized `.background` sibling so toggling `enabled` preserves view identity and never overwrites a child publisher: `LAAStudioHomeView` yields when `section == .drive` (`publishesMacCommands(for:)`), `LAAAssetsView` supplies `unpairedDriveMacCommands()` only when Bridge Drive is unavailable so `LAADriveBrowserView` owns `⌘F` Search and `⌘R` Reload cleanly, and all four Plan sub-tabs (Schedule, Payments, Routine, Goals) publish `⇧⌘N` / `⌘R`. `ConduitAppDelegate: UIResponder` invokes `LAAMacMenuBuilder.prune(_:)` in `buildMenu(with:)` to remove UIKit's `.document` and `.help` groups and prune single-window tabbing items, while `LAAMacWindow.turnOffAutomaticWindowTabbing()` sets `NSWindow.allowsAutomaticWindowTabbing = false` and `tabbingMode = .disallowed` on Catalyst windows (`LAAMacWindowConstraints.apply()`, `LAAMacSettingsWindow.attach(_:)`) and `syncAppKitMenus()` removes the empty AppKit Help menu so macOS does not inject Feedback Assistant. Escape closes the open chat. Arrow keys walk the sidebar and the chat list; Return opens the focused row.
- Sign-in stays in the Chat section, where the phone's Chats tab shows it, rather than covering the window: the other sections keep their own unpaired states.
- `mac-screens.sh --self-render` has the window draw itself into the shot (DEBUG `-laa-mac-snapshot`, at the Mac's Retina pixels, after `-laa-mac-snapshot-delay` seconds, 6 by default) for a session without the screen-recording permission `screencapture` needs; the shot has no title bar. The dev window runs with a home folder of its own (`CFFIXED_USER_HOME`): unsandboxed, the fixtures' file reads otherwise reached the real Documents folder and waited on the system's permission prompt, so no window appeared.

**Open gaps**
- The chat list's right-click menu is not added: the rows have no per-row operation today beyond opening them, so there is nothing to repeat. Hover tooltips use `help`; VoiceOver names and the selected trait are set.
- A Catalyst UI test target cannot run under ad-hoc signing (the runner and the bundle end up with different Team IDs), so `LAAMacShellUITests` compiles but needs the team-signed configuration the parent holds.
- Selecting a chat row and seeing the conversation needs a live Hermes dashboard; the rule is unit-tested and the live path is the parent's Bridge check.
- Each section's own Mac layout (Work, Today, Brain, Studio, Drive) is recorded in that section's entry.

**Checked:** 2026-12-12, laa/mac-section-commands-20261212 (identity-preserving `laaMacSectionCommands(_:enabled:)` `.background` publisher, Astrantia › Drive single-owner menu commands eliminating 3-way `focusedSceneValue` collision, and Plan › Payments/Routine `⇧⌘N`/`⌘R` commands; live isolated-lane Mac Catalyst AX menu-bar readback + 75/75 Catalyst unit tests + `laa-app-gate pre hortensia`); 2026-12-08, laa/mac-menu-cleanup-20261208 (`ConduitAppDelegate: UIResponder` + `LAAMacMenuBuilder` + `LAAMacWindow.turnOffAutomaticWindowTabbing()` `tabbingMode = .disallowed` + `Toggle Sidebar` in View; live Mac Catalyst dev AX menu readback verified File keeps only New Chat/Close/Close All, View has Toggle Sidebar without Show Tab Bar/Show All Tabs, Window has no tabbing items, and Help menu is absent; `LAAMacCatalystTests`, `laa-app-gate pre hortensia`); 2026-12-06, d1842ee46 (laa/env-opt-wp4: removed `LAAChatProjectDetail` destination from `LAAMacChatsSection` and project selection assertions from `LAAMacCatalystTests`; 1280×820 light/dark before/after captures); 2026-11-09, laa/mac-scene-active on 0f16d90a (the window's first phase; on the LAA 16 Pro Max simulator (en-US) the smoke classes and WidgetLaunchUITests ran 707 on the branch and on master, failing only ConnectionSetupUITests' five on both; personal Release built; on the Mac mini 2611090159 an employee row stayed on the opening screen and fell back after 30 seconds until the window was hidden and shown again); 2026-11-09, laa/app-polish-1109 on fdd24c03 (opening screen in the detail column, the conversation across it, list widths, self-rendered shots; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-11-03, 0d7628b5 (first shell, sidebar, chat split, window geometry and menu bar). Mac Catalyst Debug build succeeded; `LAAMacCatalystTests` 8/8 passed on the Catalyst destination with the local dev spec; the iPhone target still builds unsigned for a generic iOS destination.

## LAA Mac desktop Brain, Studio and Drive

**Siblings:** the Mac window and sidebar (`LAAMacShell`, `LAAMacSection`) · the shared desktop layout contract (see Code) · the phone's Brain, Studio and Assets screens in `LAAAppShell` · Brain's save editor, conflict copies and local vault · Studio requests, reviews and catalog · Drive browsing, preview, upload and offline saving · Usage and Work desktop layouts (other owners).

**Code**
- Shared contract: `Conduit/LAA/Mac/LAADesktopLayout.swift` (`laaDesktop`, `LAAMacListDetail`, `LAAMacEmptyDetail`, `laaReadableWidth`, `LAADesktopMetrics`).
- Brain and Doc: `Conduit/LAA/Brain/LAABrainDesktop.swift`, `Conduit/LAA/Brain/LAABrainRenderedDocument.swift`, `Conduit/LAA/Brain/LAABrainView.swift`, `Conduit/LAA/Brain/LAABrainNoteView.swift`, `Conduit/LAA/Brain/LAABrainManageNoteView.swift`, `Conduit/LAA/Brain/LAABrainLocalCreateView.swift`, `Conduit/LAA/Brain/LAABrainLocalVault.swift`, `Conduit/LAA/Brain/LAABrainSaveEditor.swift`, `Conduit/LAA/Brain/LAABrainSaveJournal.swift`, `Conduit/LAA/Brain/LAADocPaper.swift`.
- Studio: `Conduit/LAA/Studio/LAAStudioDesktop.swift`, `Conduit/LAA/Studio/LAAStudioHome.swift`, `Conduit/LAA/Studio/LAAStudioCreate.swift`, `Conduit/LAA/Studio/LAAStudioWorkBody.swift`, `Conduit/LAA/Studio/LAAStudioData.swift`, `Conduit/LAA/Studio/LAAStudioModels.swift`.
- Drive and Rules (unified 3-section Astrantia shell + cognitive-load folder taxonomy, `fup_394c2714c0d7`): `Conduit/LAA/Drive/LAADriveFolderTaxonomy.swift`, `Conduit/LAA/Drive/LAADriveDesktop.swift`, `Conduit/LAA/Drive/LAADriveBrowserView.swift`, `Conduit/LAA/Drive/LAADriveBrowseModels.swift`, `Conduit/LAA/Drive/LAADriveOperatingRulesView.swift`, `Conduit/LAA/Assets/LAAAssetsView.swift`, `ConduitTests/LAADriveFolderTaxonomyTests.swift`, `bridge/src/routes/drive.mjs`, `bridge/src/drive/google.mjs`.
- Tests: `ConduitUITests/LAAMacLibraryUITests.swift`, `ConduitUITests/LAABrainOpenPerformanceUITests.swift`, `ConduitUITests/LAADocRulesAndStudioUITests.swift`, `ConduitUITests/LAALabCaptureUITests.swift`, `ConduitTests/LAAStudioTests.swift`, `bridge/test/drive-rules.test.mjs`.

**Rulings**
- The Mac branch is `laaDesktop`, never the size class: the shell keeps the reused phone screens in a compact size class inside each column.
- A list column is its own width (`listIdealWidth`, Today's 440) once the window has room and 30% of a narrower section, never under `listMinWidth` (`LAADesktopMetrics.listWidth`). It used to be a min–max range, which a stack sets at its maximum, so every list sat at 460 (2026-11-09).
- The list column keeps the phone's search, source switching, filters and existing Bridge calls; choosing a row fills the detail column instead of pushing. The selection stays highlighted, rows highlight on hover, and each row carries a `.help` tooltip.
- Brain keeps folder browsing inside the list with a clickable breadcrumb, and a note's wiki links open in the detail column. So do a new note, a moved or renamed note and a gallery pick: the Mac never pushes a page over the list. A note moved or sent to the trash leaves the column and the list reloads (2026-11-09: a trashed note stayed selected and read as unavailable). Create, save, pin, conflict copies, recovery and the `brain:write` boundary are unchanged.
- Folder-first native Markdown, pinned notes, compact Mac source menu, quiet path navigation and save recovery under secondary menus. Drive and Studio Rules open the canonical Drive Markdown or Google Doc export in-app via a read-only Bridge endpoint; Studio work is one ruled list grouped by kind.
- A chosen Studio work opens its existing detail, preview and export rows. Drive folders open in place with a breadcrumb; files open their existing preview and metadata sheet in the detail column. Upload, share, shortcut resolution and offline saving are unchanged.
- Keyboard: ↑/↓ move the list selection, Return keeps the selected row open, ⌘F focuses search, ⌘R reloads, ⌘N creates a note.

**Open gaps**
- The parent runs the consolidated iPhone compact regression and the Mac UI tests. Physical Mac and iPhone confirmation of the three screens is pending.
- Drive's rows carry kind, updated and size on a second line rather than in four columns: the shared list column is 380 UIKit points at most (about 293 Mac points), which no four-column row fits.

**Checked:** 2026-11-28, laa/v2-design-residual (Studio's kind chips inside the glass composer are plain text, not glass on glass; a work's gallery shows its count without page dots; Doc's embed errors are Japanese like the vault's; Drive's search prompt is Search in every locale); 2026-11-27, laa/v2-design-textmax (Studio's kind chips keep each word whole: one row while it fits, then their own row or column); 2026-11-27, laa/v2-design-polish (Studio's Revise and Adopt are opaque radius-12 buttons sized to their labels (Adopt the one primary); Doc's Retry in accent); 2026-11-26, a7648be3 (Wave 2 Doc, Rules and Studio code paths); 2026-11-09, laa/app-polish-1109 on 92d8dcb5 (Doc opens and leaves notes in the detail column, list widths; on the LAA 16 Pro Max simulator (en-US) the LAA unit and UI classes ran 481 and the fixed classes again, failing only LAAAssetsUITests.testBrowsePlaySeekAndBack (master's three-second sample ends before Play); LAAMacCatalystTests 9/9 on Catalyst; Mac shots self-rendered at 900×600, 1024×768 and 1280×820; smoke 1513/1518 with only ConnectionSetupUITests' five, as on master; personal Release built); 2026-11-03, on 3937945 (the desktop layout contract) merged with b4bc197a and 55c3285c (the Mac shell). Mac Catalyst Debug build succeeded and the three screens were read in the Mac window at 900×600, 1280×820 and 1680×1050, light and dark, with and without a selection; the parent's consolidated iPhone compact run and the owner's own window check are pending.

## LAA Watch employee voice

**Siblings:** Watch employee list and call · Watch LAA Voice recording and text · iPhone Chat · voice transcription · Action button, Siri and complication · employee avatars

**Code**
- Watch screens and recorder: `ConduitWatch/LAA/LAAWatchViews.swift`, `ConduitWatch/LAA/LAAWatchVoice.swift`, `ConduitWatch/WatchLink.swift`
- Employee calls: `ConduitWatch/WatchVoiceCall.swift`, `ConduitWatch/WatchDirectCallModel.swift`, `ConduitWatch/WatchCallView.swift`, `Conduit/Watch/WatchDirectBroker.swift` (`prepareEmployee`)
- Shared wire: `Shared/WatchVoice/LAAWatchAsk.swift`, `Shared/WatchVoice/WatchVoiceWire.swift`, `Shared/WatchVoice/WatchAudioBridgeWire.swift` (`staffCall`)
- Actions and images: `ConduitWatch/TalkToHermesIntent.swift`, `scripts/laa/watch-staff-avatars.sh`

**Rulings**
- LAA Voice sends the unpolished transcription to Chat. A named employee call asks the iPhone with the engine name `staff` and the employee's profile; the iPhone takes the engine the Mac chooses (Local Live, or Gemini Live once it is on) and answers with that engine's session, which the Watch adopts. It never uses GPT-Live: a start naming `gpt_live` (an older Watch build) is refused, so the phone and the Watch update together (2026-11-28). The Watch's default Talk allows the iPhone to route a leading employee name.
- Audio is limited to 25 seconds and transferred as 16 kHz mono PCM16; a final state or the 90-second timeout stops status polling.

**Open gaps**
- Watch simulator build, snapshots and paired-device acceptance are pending, including the employee call on Local Live (2026-11-28; no build was part of that change).

**Checked:** 2026-11-28, 9fa659635 (employee call off GPT-Live, through the iPhone's engine choice; parse checks only); 2026-11-08, LAA laa/apple-watch, based on b01a62d9 (implementation; build and paired-device verification pending).

## LAA Watch employee voice and transcription

The LAA Watch can ask an employee through the iPhone and call an employee
on the engine the Mac chooses (Local Live, or Gemini Live once it is on). This is enabled only in LAA builds.

**Siblings:** Watch recording and status · iPhone WatchConnectivity receiver · employee Chat · employee call identity · Bridge transcription and its opt-in grant · CLI help and Bridge documentation.

**Code**
- Shared contract: `Shared/WatchVoice/LAAWatchAsk.swift`, `Shared/WatchVoice/WatchVoiceWire.swift`
- iPhone: `Conduit/Watch/LAAWatchAskService.swift`, `Conduit/Watch/WatchVoiceLink.swift`, `Conduit/Watch/WatchDirectBroker.swift`, `Conduit/Services/AppState.swift`, `Conduit/LAA/LAABridgeClient.swift`
- Bridge: `bridge/src/config.mjs`, `bridge/src/pairing.mjs`, `bridge/src/routes/voice.mjs`, `bridge/src/routes/devices.mjs`, `bridge/test/grant.test.mjs`

**Rulings**
- A 16 kHz PCM16 recording of at most 25 seconds is transcribed without polishing and sent to the employee's Watch chat. Only an explicit opening name selects another employee; a selected profile takes precedence.
- `voice:transcribe` remains opt-in and may be granted with a reason to the owner's LAA phone. `voice:polish` is not granted by this operation. Only devices with voice scopes exclusively can self-revoke.
- Queued WatchConnectivity state carries only request ID, phase and profile; the transcript, reply and failure stay in iPhone memory for ten minutes and are returned over a reachable status request.

**Open gaps**
- iPhone and Watch physical-device acceptance remains pending. The uncensored employee uses Talk; it has no call plan on any engine.

**Checked:** 2026-11-28, 9fa659635 (employee call engine; parse checks only); 2026-11-08, LAA laa/apple-watch, baseline b01a62d9.

- LAA employee call continuity (2026-11-11): recent same-chat context and Japanese call controls. The GPT-Live parts (persona reminders, Japanese delegation fallback, reconnect result buffering) left with GPT-Live on 2026-11-28. See `docs/laa/EMPLOYEE-CALLS.md` and `ConduitTests/LAAEmployeeCallContinuityTests.swift`.

## LAA Work v3 integration (2026-11-11)

Work presents Projects, Sessions, Decisions (with Proposals) and Tasks and opens on Projects (owner, 2026-11-23: opening a project shows its requirements, done and under way, with its Sessions; Work opened on Sessions from 2026-11-11, with projects behind 「プロジェクトを管理」 in the Sessions menu, which is gone). Decisions is the board's own section with its count on the segment, and existing answer sheets handle replies. Sessions can still be grouped by project; a project row opens `LAAWorkProjectHome` on the phone and the Mac's list and detail (`LAAWorkDesktopProjectsView`), with rename, instructions, archive and restore. A new project is the Projects section's own first button; Sessions' + makes a Session only. Skills and routines are listed in Alstroemeria › Digital, not in Hortensia (2026-12-10); Usage opens from the Work gauge. Session tools are not listed; a running session ends with one thinking.../Compacting... line (LAA Work session presentation); cached transcripts remain visible during refresh. iPhone and Mac retain their list/detail routes and existing task/session mutations.

**Siblings:** Work on iPhone and Mac · Usage · decision sheets · session tools

**Code**
- `Conduit/LAA/Today/LAAWorkHub.swift`, `Conduit/LAA/Usage/LAAUsageModels.swift` (`LAAUsageGauge`), `Conduit/LAA/Work/Decisions/LAADecisionBoardView.swift`, `Conduit/LAA/Work/LAAWorkSessionParts.swift`

**Rulings**
- Nothing sits between the title and the section switcher: the three-decision summary above the sections is gone,
  and the board is the second section (owner, 2026-11-11). Session tools are not shown (owner, 2026-11-12: the
  opened record buried the conversation under hundreds of rows).
- The Usage button's gauge points at the tightest weekly quota on the Usage list (SF Symbols' 0/33/50/67/100%
  faces, the attention colour below a fifth left, the 33% face before any reading), from the readings Work's own
  Usage state holds; opening Work refreshes them at most once a minute (2026-11-11; it was a fixed 33% face).
  On Hold services never move it, and AI Ultra's accounts count as one pool used in order (Ultra1 then Ultra2),
  read at the account with the most weekly share left (2026-12-09, when Claude Ultra went On Hold).

**Open gaps**
- Physical-device acceptance is pending.

**Checked:** 2026-12-09, laa/usage-ultra2-onhold-20261209 (the gauge skips On Hold services and reads AI Ultra as one pool; `LAAUsageWidgetTests.testTheWorkGaugeFollowsTheLowestWeeklyQuota`); 2026-11-27, laa/v2-design-polish (Settings' Skills row aligned with the other rows); 2026-11-23, laa/c5-staff-models (Projects first and default on the phone and the Mac, its rows to the project page; 「プロジェクトを管理」 and Sessions' 新しいプロジェクト removed: LAAShellNavigationUITests, LAADecisionUITests, LAAWorkUITests, LAAPaseoUITests); 2026-11-12, worktree-agent-a4dbc87bb9712dec4 (the work record disclosure removed); 2026-11-11, worktree-agent-a582bebf107764004 (the Usage gauge follows the lowest weekly quota; LAAUsageWidgetTests); 2026-11-11, worktree-agent-aa67fa8ebdbcc3c60 (the board as a section, the summary removed); 2026-11-11, 2b5760d5 (Work v3 contracts).


## LAA Drive stage 2 browsing and playback

**Siblings:** Studio tab · Drive browsing, thumbnails and playback · Bridge Drive API

**Code**
- `Conduit/LAA/Drive/`, `Conduit/LAA/Assets/`, `bridge/src/drive/google.mjs`, `bridge/src/routes/drive.mjs`
- Direct playback from Google: `Conduit/LAA/Drive/LAADriveDirectStream.swift`, `Conduit/LAA/Drive/LAADrivePlayer.swift`, `Conduit/LAA/LAABridgeStatus.swift`, `bridge/src/google/connection.mjs` (`scopedAccessToken`), `bridge/test/drive-stream.test.mjs`
- `bridge/bench/drive-browse-models-test.mjs`, `bridge/bench/drive-thumbnails-test.mjs`, `bridge/bench/drive-native-playback-test.mjs`, `bridge/bench/drive-integration-typecheck.mjs`

**Rulings**
- Drive keeps the previous listing during refresh and stores layout and order per folder. Media opens with the cached poster. Playback uses bounded ranges with permission and version validation; reads can retry once after OAuth refresh. Thumbnail transfers have bounded concurrency and a protected disk cache.
- Drive audio and video stream straight from Google with a Bridge grant: the media URL and a `drive.readonly`-only token (about an hour), never cached or logged; the Bridge ranges are the fallback, and Studio media (files on the Mac) stay on the Bridge (2026-11-29, the owner). A Google token problem answers 503, never 401, so the device keeps its pairing.

**Open gaps**
- Physical-device acceptance covers Wi-Fi latency, full playback, Picture in Picture, AirPlay and background audio. See `docs/laa/DRIVE-PLAYER-API.md`.

**Checked:** 2026-11-29, laa/drive-direct-stream, baseline ba75dbdf0 (Bridge drive-stream, drive and google tests; a real Drive video answered 206 from `www.googleapis.com` with no redirect).

## LAA iPhone Use permission (Dynamic Island)

An agent that finds the owner's iPhone open (in use) asks in the Dynamic Island before operating it.

**Siblings:** `laa-phone unlock`/`lock` and the iPhone MCP (`/Users/laa/dev/laa-jev/phone`, outside this repo) · the turn Live Activity (same glass, disc and type) · the decision board (another owner answer that reaches the Mac; not used here because the answer must come from the phone in use, within seconds) · the upstream App Store build (none: LAA only) · Mac Catalyst (none: no Live Activities)

**Code**
- Attributes, phases and the answer intent (app and widget): `Shared/Widgets/LAAPhoneUseActivity.swift`
- Dynamic Island and Lock Screen: `ConduitWidgets/LAA/LAAPhoneUseLiveActivity.swift`, `ConduitWidgets/LauncherWidgets.swift`, copy in `Conduit/LAA/LAACopy.swift`
- Token registration and answers: `Conduit/LAA/PhoneUse/LAAPhoneUseService.swift`, started in `Conduit/ConduitApp.swift`
- Foreground token reconciliation and serialized registration: `ConduitTests/LAAPhoneUseTokenTests.swift`
- Bridge requests, routes, APNs push-to-start and the CLI: `bridge/src/phone-use/`, `bridge/src/cli-phone-use.mjs`, `bridge/test/phone-use.test.mjs`

**Rulings**
- A locked iPhone is unlocked, operated and locked again without asking. An open one is never pressed before the owner allows it; Allow leaves it unlocked at the end (2026-11-12, the owner).
- The Bridge starts the activity by push-to-start; the owner's answer is the only way an open iPhone is operated. Don't Allow, no answer within 90 s, or no way to ask returns `in_use`. While operating, the activity stays with Stop; Stop, `lock` or the idle/limit guard ends it.
- Answers are accepted only from the device that registered the push-to-start token.
- On launch, foreground entry and a background wake, the app reads ActivityKit's current push-to-start token and registers it again; the token-update stream remains active. Registration writes are serialized so an older request cannot overwrite a newer token. APNs start pushes expire with the answer/session deadline. APNs acceptance and activity-token registration have separate timestamps; an expired request without an activity token reports `delivery_unconfirmed`, never permission to operate or proof that the owner saw it.

- The end push needs the activity's update token, which iOS may never hand over for an activity a push started (seen on the simulator). Without it, `end` wakes the app with a background push (`laa_phone_use`) to the app's own push token, registered with the start token; the app reads each activity's request (`GET /v1/phone-use/requests/{id}`) whenever it runs and ends one whose request closed. Stop on a closed request ends it too.

**Open gaps**
- iOS may hold back a background push (Low Power Mode, an app the owner force-quit): then an ended activity stays until the app next runs, Stop is tapped, or the session limit passes. Checked on the owner's iPhone (BUS-325).

**Checked:** 2026-11-12, laa/phone-use-permission, baseline 0d2fe78a (Bridge phone-use tests, laa-phone tests, simulator UI tests).

## LAA weekly habits and avoid-habits

The Bridge weekly habits store and CLI (`laa-bridge habits`). The legacy standalone Habits UI segment in Hortensia's Today tab was removed on 2026-12-04 in favor of Today's 3 internal tabs (`予定 / 支払い / ルーティン`).

**Siblings:** the Bridge HTTP endpoints · the agents' CLI (`laa-bridge habits`) · Monet's `owner-manager` skill in HQ · the contract (`bridge/docs/habits.md`) · Today's Routine slot (`Conduit/LAA/Today/Routine/LAATodayRoutineSlot.swift`)

**Code**
- Bridge store, service, routes and CLI: `bridge/src/habits/store.mjs`, `bridge/src/habits/service.mjs`, `bridge/src/habits/dates.mjs`, `bridge/src/routes/habits.mjs`, `bridge/src/cli-habits.mjs`, `bridge/docs/habits.md`
- Tests: `bridge/test/habits-service.test.mjs`, `bridge/test/habits-api.test.mjs`, `bridge/test/habits-cli.test.mjs`, `bridge/test/habits-ui-fixture.mjs`

**Rulings**
- A week runs Monday to Sunday in Tokyo; a habit is checked at most once a day; the weekly target is a number of days (the parent session's decision, 2026-11-14; the owner can change it).
- No deadlines, notifications, reminders, streaks, scores or warnings. An avoid-habit over its limit shows its count and nothing else.
- Habits never read or write Google Calendar and work when Calendar is disconnected.
- Nothing creates a habit but the owner, or an agent the owner asked. Agents write only through the CLI with a name and a reason, which the history shows.
- Stopping a habit archives it; the history restores it. There is no deletion.
- Legacy Hortensia Habits UI was cleanly removed on 2026-12-04; daily routine UX moves into Today › ルーティン (`Conduit/LAA/Today/Routine/LAATodayRoutineSlot.swift`).

**Open gaps**
- Bridge endpoints remain intact for backward compatibility until Routine migration (`fup_454d2876fd52`) completes.

**Checked:** 2026-12-04, laa/today-shell-calendar-glass-20261204 (removed legacy Hortensia Habits UI/test files; Bridge habits store/CLI/tests preserved intact); 2026-11-14, wt-habits-20261114, baseline 38a21578.

## LAA Liquid Glass interaction springs

The press, bar and week springs every LAA glass control shares, and what each becomes under Reduce Motion (owner request 2026-12-22, Iris). The owner adopted the values on 2026-12-22 from the simulator preview; they come from simulation and are not frame-measured on a device.

**Siblings:** kit press style and segmented bar (`LAAButtonStyle`, `LAASegmentedBar`, Usage's token history) · the iPhone glass tab bar's lens landing, card morph and arrival (`LAAGlassTabBar`) · the app's press styles through `LAAGlassMotion.tactilePress` (`LAATactilePressButtonStyle`, `LAATactileButtonStyle`, `LAAActionButtonLabel`, the Mac sidebar's selection) · Plan's week strip (day selection, period step, swipe settle, jump to today), the Today badge and the calendar mode dock (`LAATodayCalendarGlassViews`) · the working bar and jump button above the composer (`LAAWorkingControl`) · the chat composer's trays, action row and send face (`ComposerBar`) · the group room composer's mention list and recipient row (`GroupRoomComposer`) · the read-aloud bar and the minimised live voice bar · the design text `docs/laa/DESIGN.md` (会話の背景と動き) · not needed: the Watch and CarPlay (no `LAAGlassMotion` or kit springs there); calls keep their own springs (`LAAEmployeeCallView`, not changed); the vanilla Conduit build keeps `ConduitMotion` (every change is `#if LAA_BUILD`).

**Code**
- Springs and Reduce Motion: `Vendor/LAAKit/Sources/LAAKit/Motion/LAAInteractionMotion.swift`; the simulation it came from: `docs/laa/motion/springs-20261222.json`.
- App presets (`.tactilePress` = button, `.bar`, `.week`, `crossFade`, `transition`): `Conduit/LAA/Design/LAAGlass.swift`.
- Call sites: `Vendor/LAAKit/Sources/LAAKit/TabBar/LAAGlassTabBar.swift`, `Vendor/LAAKit/Sources/LAAKit/Controls/LAAButtons.swift`, `Conduit/LAA/Today/LAATodayCalendarGlassViews.swift`, `Conduit/LAA/Design/Transcript/LAAWorkingControl.swift`, `Conduit/Views/Components/ComposerBar.swift`, `Conduit/Views/Components/GroupRoomComposer.swift`, `Conduit/Views/ReadAloudPlayerBar.swift`, `Conduit/Views/MinimisedLiveVoiceBar.swift`.
- Capture switches (simulator Debug only, `-LAA_FORCE_REDUCE_MOTION`, `-LAA_FORCE_REDUCE_TRANSPARENCY`): `Conduit/LAA/Design/LAAMotionCapture.swift`, `Conduit/ConduitApp.swift`.
- Tests: `Vendor/LAAKit/Tests/LAAKitTests/InteractionMotionTests.swift`, `ConduitTests/LAADesignTokensTests.swift`, `scripts/tests/test_laa_interaction_motion.py`, `ConduitUITests/LAAMotionPreviewUITests.swift`; the `HortensiaMotion` scheme in `project-cloud.yml` runs them with the UI classes they touch and keeps screen recordings (no Xcode Cloud workflow uses it).

**Rulings**
- One source: the three springs live in `LAAInteractionMotion` and the app reads them through `LAAGlassMotion`; a glass control does not write its own `.spring(...)` (`scripts/tests/test_laa_interaction_motion.py` guards the call sites). Finger tracking (`interactiveSpring`, `LAAGlassMotion.follow`) is not a landing and keeps its own tight spring.
- Values (owner-adopted 2026-12-22): button response 0.22 s, bar 0.34 s, week 0.44 s, damping fraction 0.85 for all three. The criterion is settling, the first frame after which a step from rest stays within ±2 % of its target: about 150, 233 and 300 ms at 60, 90 and 120 Hz, with a 0.63 % overshoot. `response` is the undamped period, not a duration; the first 90 % crossing is earlier (about 112, 172 and 223 ms). The slower set 0.29 / 0.46 / 0.59 s, whose first 90 % crossing matches those settling times, came from comparing the other criterion and is kept for comparison only. All of these are simulation.
- Roles: button = a press, and a control changing its face in place (the send face, the Today badge, the dock's Today lens); bar = a lens or bar travelling or a tray opening (tab lens landing, card morph and arrival, dock lens and Agenda toggle, working bar and jump button, composer trays and action row, group room rows, read-aloud and live voice bars); week = Plan's week strip.
- Reduce Motion never springs, moves or scales: travel (a lens landing, the card morph, a tray, the pill growing) happens at once, and a change in place (the week strip's selection and page, the floating row, the send face, the kit button press, the segmented bar's selection) cross-fades for 150 ms. Matched geometry is off under Reduce Motion (the week highlight, the segmented pill). Press styles that already pin their scale under Reduce Motion stay instant.

**Open gaps**
- Device timing: the owner adopted the look from the simulator preview (light and dark, Reduce Motion, Reduce Transparency). Device frame timing at 60 and 120 Hz is not measured; the simulator recording runs at 60 frames a second.
- Canon: the HQ design tokens (hq/design/tokens.json, outside this repo) have no button, bar or week spring under `motion.spring`, and the design text still names `snappy` as the default spring for touchables and the tab lens landing. The owner adopted the values on 2026-12-22, so the token owner adds them there and regenerates `LAAMotionToken`; the kit change also goes upstream on the next LAA Kit sync (`Vendor/LAAKit/SNAPSHOT.json` records the local hashes).
- Settings-owned controls (`LAAChromeIconButton`, `LAAComponents`, `LAAGlassActionButton`) came with the settings work: their presses take the button spring through `.tactilePress`, but the segmented control's selection stays on `.snappy` until that work's owner moves it. The Mac dock's own switch (`animate`) stays on `.snappy`. The action and tab glyph animations (`LAAMotionActionIcon`, `LAAMotionTabIcon`) are timed artwork inside a control, not a landing, and stop under Reduce Motion; they keep their own curves.
- Week movement by VoiceOver uses the previous and next buttons; the strip itself has no adjustable action yet.

**Checked:** 2026-12-22, laa/liquid-glass-motion-20261222 (springs from the simulated values, owner-adopted 2026-12-22; Reduce Motion cross-fade or instant; kit `InteractionMotionTests`, `LAADesignTokensTests`, `scripts/tests/test_laa_interaction_motion.py`; preview stills and recordings from `LAAMotionPreviewUITests` on the Grok Build Mac VM)

## Search

Unified cross-domain search, per-surface search fields, Spotlight indexing, and App Intents entities in the LAA app (Hortensia) and Bridge.

**Siblings:** iPhone unified search sheet (Chats top bar magnifying glass) · Mac unified search sheet (`⌘K` and sidebar Quick Search) · Chats full-text search · In-chat search · Doc (Brain and HQ notes) search · Drive search (Workspace and Ultra kept separate) · Core Spotlight and App Intents (`IndexedEntity`, `LAASearchAppIntent`) · Alstroemeria cross-cutting search of tools, models, routines and skills (external link only, never duplicated)

**Code**
- Client normalizer, internal filter, models, router, Spotlight, intents, settings and unified UI: `Conduit/LAA/Search/LAASearchCopy.swift`, `Conduit/LAA/Search/LAASearchNormalizer.swift`, `Conduit/LAA/Search/LAASearchInternalFilter.swift`, `Conduit/LAA/Search/LAASearchModels.swift`, `Conduit/LAA/Search/LAASearchEngine.swift`, `Conduit/LAA/Search/LAASearchRouter.swift`, `Conduit/LAA/Search/LAAUnifiedSearchView.swift`, `Conduit/LAA/Search/LAASpotlightIndexer.swift`, `Conduit/LAA/Search/LAASearchAppIntents.swift`, `Conduit/LAA/Search/LAASearchSettingsRow.swift`
- Shared search field and Brain local normalization: `Conduit/LAA/Design/LAASearchField.swift`, `Conduit/LAA/Brain/LAABrainIndex.swift`, `Conduit/LAA/Brain/LAABrainView.swift`
- App shell, Mac commands/sidebar, Settings, Shortcuts and URL routing: `Conduit/ConduitApp.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/Mac/LAAMacSection.swift`, `Conduit/LAA/Mac/LAAMacCommands.swift`, `Conduit/LAA/Mac/LAAMacSidebar.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`, `Conduit/Views/AuxiliaryViews.swift`, `Conduit/Intents/StartVoiceConversationIntent.swift`, `Conduit/LAA/Assets/LAAAssetsView.swift`
- Bridge FTS5 index, service and routes: `bridge/src/search/normalize.mjs`, `bridge/src/search/internal-filter.mjs`, `bridge/src/search/index.mjs`, `bridge/src/search/service.mjs`, `bridge/src/routes/search.mjs`, `bridge/src/routes/brain.mjs`, `bridge/src/routes/index.mjs`, `bridge/src/http.mjs`, `bridge/src/brain/service.mjs`
- Tests: `bridge/test/search.test.mjs`, `ConduitTests/LAASearchTests.swift`, `ConduitTests/LAASearchSnapshotTests.swift`

**Rulings**
- Internal machine turns (`audience == "internal"`, internal `displayKind`, Bridge origin headers, `RESULT:` slips) never appear in unified search, snippets, or Core Spotlight (`LAASearchInternalFilter` and `bridge/src/search/internal-filter.mjs`).
- Japanese queries fold NFKC/case/hiragana-to-katakana and strip prolonged vowel marks (`ー`) consistently across client, Bridge SQLite FTS5 trigram index, and Brain local vault search. Typing `【記入】` in owner search returns up to 50 unfilled Brain notes without truncation.
- Workspace Drive (`drive_workspace`) and Ultra Drive 30TB (`drive_ultra`) remain separated in domains, UI filter chips, result groups, deep links, and offline caches (hq/tools/STORAGE.md).
- Brain local-only notes (`!zone.jev`) never leak body snippets into Core Spotlight or `IndexedEntity` caches (`contentDescription = nil`), restricted Brain areas require `includeRestricted=1` + `brain:owner`, Triteleia/Journal (`/Users/laa/dev/journal`) is never indexed, and one master Settings toggle clears all Spotlight items and AppEntities immediately when disabled.
- Tool/feature/model/schedule/skill search lives in Alstroemeria; unified search renders only an external link card when configured via `LAA_ALSTROEMERIA_URL` and never duplicates that index.
- Remote search (`GET /v1/search`), the Spotlight sync (`GET /v1/search/spotlight`) and the HQ doc reader (`GET /v1/search/doc`) decode `LAASearchPayload` / `LAASpotlightSyncPayload` / `LAASearchHQDocPayload` directly: `LAABridgeClient` already unwraps the Bridge `{data, requestId}` envelope, so the client never adds a second `data` level (2026-12-10: the nested wrapper made every remote search fall back to local results and every Spotlight sync and HQ doc open fail with `keyNotFound(data.data)`; `LAASearchTests.testSearchAndSpotlightPayloadsDecodeThroughBridgeClient` decodes the real wire shape through the client).
- Both iPhone (`LAAAppShell`) and Mac (`LAAMacShell`) share `LAASpotlightSyncGate` (`Conduit/LAA/Search/LAASpotlightIndexer.swift`) so cold launches defer Spotlight indexing by 3 s, focus/foreground toggles suppress unchanged syncs for 120 s, and roster/session count bursts coalesce behind a 30 s cooldown; `LAASpotlightIndexer.syncFromApp` runs CoreSpotlight batch indexing and `indexAppEntities` off `@MainActor` and skips unchanged domains via `LAASpotlightChangeTracker` (2026-12-11: iPhone build `2612102035`/`2612111124` previously fired 223 `/v1/search/spotlight` calls/day and 0.6–4.5 s bursts on every activation).

**Open gaps**
- Live calendar and Studio search results populate once those cached adapters return a warm snapshot; cold first fetches do not block search past the latency budget.
- Core Spotlight continuation relies on `CSSearchableItemActionType` handling at runtime on iOS/macOS; Xcode Catalyst unit/snapshot tests verify attributes, clearing, and deep-link routing in-process.

**Checked:** 2026-12-11, laa/iphone-spotlight-gate-20261211 (shared LAASpotlightSyncGate wired into iPhone LAAAppShell + off-MainActor unchanged-domain dedup in LAASpotlightIndexer); 2026-12-10, e4c2a56c3 (laa/search-hqdoc-envelope-20261210)

