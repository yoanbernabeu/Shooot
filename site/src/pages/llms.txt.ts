// llms.txt (https://llmstxt.org): a plain-Markdown summary of Shooot for AI assistants and search engines.
import type { APIRoute } from 'astro';
import { groups, next, later } from '../features';
import { repo, siteUrl, tagline, version, installCurl, installBrew, faq } from '../site';

export const GET: APIRoute = () => {
  const lines: string[] = [
    '# Shooot',
    '',
    `> ${tagline}`,
    '',
    `Shooot is a native macOS menu bar app (Swift), version ${version}. It requires macOS 26 or later, runs on Apple silicon and Intel, and is available in English, French and Spanish. It is free and open source under the MIT license, with no account, no cloud, no telemetry and no network requests. It is not notarized by Apple; both install methods remove the quarantine flag.`,
    '',
    '## Install',
    '',
    `- Terminal: \`${installCurl}\``,
    `- Homebrew: \`${installBrew}\``,
    `- Zip: ${repo}/releases`,
    '',
    '## Pages',
    '',
    `- [Home](${siteUrl}/): overview with screenshots of the app`,
    `- [Features](${siteUrl}/features/): every feature, one line each`,
    `- [Changelog](${siteUrl}/changelog/): what changed in each version`,
    `- [Source code](${repo}): MIT, Swift`,
    `- [Report a bug](${repo}/issues/new/choose)`,
    '',
  ];
  for (const g of groups) {
    lines.push(`## Features: ${g.title}`, '');
    for (const [name, detail, keys] of g.rows) lines.push(`- ${name}: ${detail}${keys ? ` (${keys})` : ''}`);
    lines.push('');
  }
  lines.push('## Roadmap', '', ...next.map((r) => `- Next: ${r.name}: ${r.text}`), ...later.map((r) => `- Later: ${r.name}: ${r.text}`), '');
  lines.push('## FAQ', '', ...faq.flatMap(([q, a]) => [`### ${q}`, '', a, '']));
  return new Response(lines.join('\n'), { headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
};
