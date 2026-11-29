export const repo = 'https://github.com/yoanbernabeu/Shooot';

// Latest version, read at build time from the first "## x.y.z" heading of CHANGELOG.md.
import changelog from '../../CHANGELOG.md?raw';
export const version = changelog.match(/^## (\d+\.\d+\.\d+)/m)?.[1] ?? '';
