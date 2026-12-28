# Changelog

## 1.4.3 | 2026-12-28

- Fixed Claude Code refreshes timing out on Macs with busy 7-day histories, where the app kept showing "Couldn't refresh" even though Claude Code was working.
- Fixed weekly reset times that cross into the next year (such as Jan 2, 2027) on per-model Claude rows, and added support for Claude Code 2.1.358's cached per-model limits.
- CLI version in the Claude tab now updates automatically after Claude Code updates in the background, without restarting the app.

## 1.4.2 | 2026-12-12

- Fixed the menu bar and Dock going blank for Claude after Claude Code 2.1.340 changed how /usage prints your limits. The window only showed the per-model weekly row.
- If Claude Code changes its format again, your session and weekly numbers keep showing, and the window tells you when some of it couldn't be read.
- When Antigravity pauses a 5-hour limit because that group's weekly limit is used up, the window now says it doesn't apply until the weekly limit resets.

## 1.4.1 | 2026-12-07

- On a work or enterprise Claude account with usage credits, Settings no longer shows the 5-hour and weekly choices for the menu bar and Dock. It shows what you're tracking instead, such as $179.52 of $2,000.00, resets Jan 1, with the dollars or percent choice.
- The Dock icon reads more cleanly for usage credits: 1.8k over "$ left", or 180 over "of $2k", with a larger second line.

## 1.4.0 | 2026-12-07

- Work and enterprise Claude accounts with usage credits now show what you've spent against your cap, such as $180 of $2,000, with the reset date and a pace line, in the menu bar, the Dock and the window. Settings lets you show it in dollars or as a percent.
- On Pro or Max with usage credits turned on, the window adds a Usage credits row under your limits, and alerts tell you as your spending climbs.
- A Claude plan with no session or weekly limits now says so instead of showing an error.
- Settings shows which kind of Claude account was found, with a Check again button for when your plan changes.

## 1.3.0 | 2026-12-05

- Antigravity support: a new Antigravity tab shows the 5-hour and weekly limits for its Gemini models and its Claude and GPT models, with reset times and a pace line. If Antigravity isn't installed, the tab links to Google's install page.
- Antigravity joins the menu bar, the Dock and usage alerts alongside Claude Code and Codex.
- Each tool now shows its own logo in its tab and menu bar item.

## 1.2.0 | 2026-12-03

- Choose whether the app shows what you've used or what's left. The setting now covers the menu bar, the window and the Dock, and your current Dock choice carries over.

## 1.1.3 | 2026-12-02

- When Codex stops you at a limit, the app now shows that limit as full, even if the last reading Codex logged was 99%.

## 1.1.2 | 2026-12-01

- Works with the Claude Code that comes with the Claude desktop app, so a Mac with only the desktop app now shows its limits.
- Choosing an app instead of the claude tool in Settings no longer causes a "Permission denied" error.
- When Claude Code isn't signed in, the app shows how to sign in instead of "No plan limits to show".

## 1.1.1 | 2026-11-29

- The menu bar shows a level bar beside each number that fills as you use more, in place of the three small bars.
- Usage alerts no longer repeat for a limit you already hit, and a full limit says so.
- Window rings use the same solid green, amber and red as the Dock.

## 1.1.0 | 2026-11-27

- A full limit counts down to its reset in the menu bar and Dock.
- New setting: Dock rings can count down instead of filling up.
- Show Fable's weekly limit as the weekly number.
- Dock rings are one solid color.
- Your last numbers show right away when the app opens.
- The Dock keeps its number after sleep.
- A failed refresh keeps your last numbers and retries.
- Usage past 100% shows as full.
- A cleaner app icon.

## 1.0.3 | 2026-11-23

- Codex limits now match what Codex shows, even when a Codex session started the day before.
- When a Codex window resets, it shows 0% used instead of a dash.

## 1.0.2 | 2026-11-23

- New versions now show up as soon as you open the app, not only once a day.
- Check for updates and see your version right in Settings > About.

## 1.0.1 | 2026-11-23

- The menu bar and Dock no longer show a warning while your first reading is loading.

## 1.0.0 | 2026-11-23

- See your Claude Code and Codex plan limits in the menu bar and the Dock, with no cookie or API key to paste.
- Know when each limit resets, and whether you're on pace to run out before it does.
- See what's using your Claude limit, from activity on this Mac only.
