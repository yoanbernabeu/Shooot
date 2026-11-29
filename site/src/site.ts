export const repo = 'https://github.com/yoanbernabeu/Shooot';

// Latest version, read at build time from the first "## x.y.z" heading of CHANGELOG.md.
import changelog from '../../CHANGELOG.md?raw';
export const version = changelog.match(/^## (\d+\.\d+\.\d+)/m)?.[1] ?? '';

export const siteUrl = 'https://yoanbernabeu.github.io/Shooot';
export const tagline = 'Free, open-source screenshot app for macOS: capture, record, annotate, hide personal info and find any capture by its text. Nothing leaves your Mac.';
export const installCurl = 'curl -fsSL https://raw.githubusercontent.com/yoanbernabeu/Shooot/main/scripts/install.sh | bash';
export const installBrew = 'brew install yoanbernabeu/tap/shooot';

// Home page FAQ, also published as FAQPage structured data and in llms.txt.
export const faq: [question: string, answer: string][] = [
  ['Is it really free?', 'Yes. MIT license, no paid tier, no account, no trial.'],
  ['Why does macOS ask for Screen Recording?', 'macOS requires it for any app that reads the screen. Shooot only looks at your screen when you capture or record, and makes no network requests.'],
  ['Why isn’t it notarized?', 'Notarization needs a paid Apple account. The install script and Homebrew remove the quarantine flag for you. With the zip from Releases, run: xattr -dr com.apple.quarantine /Applications/Shooot.app'],
  ['Does it record video or GIFs?', 'Yes. Record an area, a window or the full screen as an MP4 or a GIF, with the same viewfinder as captures.'],
  ['How do I update or uninstall?', 'Run the install command again, or brew upgrade shooot. To uninstall, move the app to the Trash, or brew uninstall --zap shooot.'],
];
