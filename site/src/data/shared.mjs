import config from './repo.json' with {type:'json'};
import {readRepository} from './repository.mjs';
export const stats = await readRepository(config);
export const repo = 'https://github.com/'+config.owner+'/'+config.repo;
// Every Download button downloads the app directly (signed, notarized DMG from the latest release).
export const dmgUrl = config.dmg || repo+'/releases/latest/download/AIUsageMenu.dmg';
export const base = 'https://aiusagemenu.com';
export const compatibility='Works with Claude Pro, Max, Team and Enterprise, including work accounts with a usage credits cap (shown in dollars), ChatGPT plans for Codex, and Antigravity. API keys bill per token with no cap, so there is nothing to track.';
export const labels={home:'Home','claude-code-usage':'Claude Code usage','codex-usage':'Codex usage','claude-usage-limits':'Claude usage limits','claude-weekly-limits':'Claude weekly limits','claude-code-limits':'Claude Code limits','claude-guest-pass':'Claude guest pass','codex-5-hour-limit':'Codex 5-hour limit','codex-usage-dashboard':'Codex usage dashboard','antigravity-usage-limits':'Antigravity usage limits','antigravity-cli':'Antigravity CLI','antigravity-pricing':'Antigravity pricing','claude-pro-limits':'Claude Pro limits','claude-usage-credits':'Claude usage credits','claude-code-vs-codex-vs-antigravity':'Claude Code vs Codex vs Antigravity','open-source':'Open source',privacy:'Privacy & Legal',compare:'Compare',download:'Download'};
export const pathFor=id=>id==='home'?'/':'/'+id;
// Guide pages: explainers with a quick answer, commands, sources and a visible "Last checked" date.
export const guides=['claude-code-usage','codex-usage','claude-usage-limits','claude-weekly-limits','claude-code-limits','claude-guest-pass','codex-5-hour-limit','codex-usage-dashboard','antigravity-usage-limits','antigravity-cli','antigravity-pricing','claude-pro-limits','claude-usage-credits','claude-code-vs-codex-vs-antigravity'];
export const icons={home:'app-window','claude-code-usage':'terminal-window','codex-usage':'code','claude-usage-limits':'gauge','claude-weekly-limits':'calendar-check','claude-code-limits':'timer','claude-guest-pass':'calendar-blank','codex-5-hour-limit':'hourglass','codex-usage-dashboard':'chart-bar','antigravity-usage-limits':'gauge','antigravity-cli':'terminal','antigravity-pricing':'tag','claude-pro-limits':'chart-line-up','claude-usage-credits':'coins','claude-code-vs-codex-vs-antigravity':'squares-four','open-source':'git-branch',privacy:'lock-simple',compare:'scales',download:'download-simple'};
// The date each page's facts were last checked against the vendor's own pages. Change one only after rechecking that page.
const checked={'claude-usage-limits':'2026-11-28','claude-weekly-limits':'2026-11-28','claude-code-limits':'2026-11-28','claude-guest-pass':'2026-11-28','codex-5-hour-limit':'2026-11-28','codex-usage-dashboard':'2026-12-05','antigravity-usage-limits':'2026-12-05','antigravity-cli':'2026-12-05','antigravity-pricing':'2026-12-05','claude-pro-limits':'2026-12-05','claude-usage-credits':'2026-12-07','claude-code-vs-codex-vs-antigravity':'2026-12-05'};
export const dates=Object.fromEntries(Object.keys(labels).map(id=>[id,checked[id]??'2026-11-23']));
export const visuals={
  'hero-dark':'Claude Code usage window beside the live menu bar gauge and Dock donut on a dark Mac desktop',
  'hero-light':'Claude Code usage window, menu bar gauge and Dock icon on a light Mac desktop',
  trio:'AI Usage Menu Dock gauges at 30%, 72% and 94% usage',
  pair:'Claude Code and Codex usage windows showing session and weekly limits',
  terminal:'Claude Code /usage output alongside the same limits in AI Usage Menu',
  breakdown:'Contributing activity ranked by request share in the Claude Code tab',
  privacy:'Local data flow from Claude Code and Codex into AI Usage Menu',
  code:'Swift source files for the local Claude Code and Codex readers',
  compare:'Comparison of data sources used by Mac usage trackers',
  onboarding:'First launch of AI Usage Menu on macOS',
  'strips-dark':'Menu bar gauges on a dark desktop at healthy, near-limit and critical usage',
  'strips-light':'Menu bar gauges on a light desktop at healthy, near-limit and critical usage'
};
export const feature={home:'hero-dark','claude-code-usage':'terminal','codex-usage':'pair','claude-usage-limits':'trio','claude-weekly-limits':'trio','claude-code-limits':'terminal','claude-guest-pass':'trio','codex-5-hour-limit':'pair','codex-usage-dashboard':'pair','antigravity-usage-limits':'trio','antigravity-cli':'trio','antigravity-pricing':'trio','claude-pro-limits':'trio','claude-usage-credits':'trio','claude-code-vs-codex-vs-antigravity':'pair','open-source':'code',privacy:'privacy',compare:'compare',download:'onboarding'};
