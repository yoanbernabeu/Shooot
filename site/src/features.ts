// Feature list and roadmap, shared by the features page and llms.txt so they never drift.
import type { ImageMetadata } from 'astro';
import roadmap from '../../ROADMAP.md?raw';
import modeArea from './assets/screens/mode-area.png';
import modeOverlay from './assets/screens/mode-overlay.png';
import editor from './assets/screens/editor.png';
import background from './assets/screens/background.png';
import redactAfter from './assets/screens/redact-after.png';
import history from './assets/screens/history.png';
import modeShortcuts from './assets/screens/mode-shortcuts.png';
import studio from './assets/screens/studio.png';

export type Row = [name: string, detail: string, keys?: string];
export interface Group { id: string; title: string; line: string; img: ImageMetadata; alt: string; rows: Row[] }

export const groups: Group[] = [
  { id: 'capture', title: 'Capture', line: 'Every way to grab the screen.', img: modeArea, alt: 'Area selection with the pixel loupe', rows: [
    ['Area', 'Pixel loupe, live size readout, optional handles to resize the frame before capturing', '⇧⌘2'],
    ['Window', 'Click any window, with or without its shadow', '⇧⌘6'],
    ['Full screen', 'The whole screen in one key', '⇧⌘1'],
    ['Scrolling', 'Scroll the content, Shooot stitches one tall image; optional auto-scroll', '⇧⌘7'],
    ['Text (OCR)', 'Select any text on screen, it lands on the clipboard', '⇧⌘8'],
    ['QR codes', 'Read and copied from any capture, on device'],
    ['Previous area', 'Capture the same frame again, one key', '⇧⌘9'],
    ['All-in-one', 'Area, window, screen, scrolling and text from one shortcut', '⌃⇧⌘2'],
    ['Self-timer', 'Area or screen after 3, 5 or 10 seconds'],
    ['Video', 'Record an area, a window or the full screen as MP4, 30 or 60 fps, with computer audio, the microphone and the camera of your choice', '⌃⇧⌘5'],
    ['Camera', 'Built-in, iPhone or USB camera in a bubble you place on screen; press C in the viewfinder'],
    ['Show clicks', 'A yellow ring marks every click in the recording'],
    ['GIF', 'Same viewfinder, a looping GIF sized for chats and docs', '⌃⇧⌘G'],
    ['Colour picker', 'Any pixel on screen, copied as HEX, RGB or HSL in sRGB', '⌃⇧⌘C'],
    ['Pixel colour', 'Press C during a selection to copy the colour under the cursor'],
    ['Fixed sizes', 'Press F during a selection for preset sizes, like 1280 × 800'],
    ['Selection keys', 'Space switches area and window, ⇧ makes it square, hold Space to move it'],
    ['Clean desktop', 'Hide desktop icons while you shoot'],
  ]},
  { id: 'after', title: 'After a capture', line: 'Decide in a second, or later.', img: modeOverlay, alt: 'The quick-access card after a capture', rows: [
    ['Quick-access card', 'Appears in a corner: annotate, copy, pin, show in Finder or trash'],
    ['Drag & drop', 'Drag the card straight into Slack, Mail, Figma or any app'],
    ['Auto-close', 'After 5, 10 or 20 seconds, or never'],
    ['Restore closed preview', 'Bring back the card you dismissed too fast'],
    ['Pin to screen', 'Float a capture above every window'],
    ['Copy and save', 'Clipboard, a folder of your choice, or both'],
    ['File names', 'Your own pattern with {date}, {time}, {n}, {kind}, {app} and {window}'],
    ['Formats', 'PNG or JPEG, full Retina resolution or standard 1×, optional maximum width'],
  ]},
  { id: 'annotate', title: 'Annotate', line: 'Point at what matters.', img: editor, alt: 'The editor with an arrow, a counter and a label', rows: [
    ['Shapes', 'Arrow, rectangle, ellipse, line'],
    ['Text', 'Labels in several sizes'],
    ['Highlighter and pen', 'Mark text or draw freehand'],
    ['Counter', 'Numbered steps, 1 2 3 or A B C'],
    ['Spotlight', 'Dim everything except what matters'],
    ['Smart eraser', 'Brush over anything, it is filled with the background around it', 'E'],
    ['Remove background', 'Isolate a person, a product or a logo on transparency, on your Mac', '⇧E'],
    ['Crop, rotate, flip', 'Rotate with ⌘R and ⇧⌘R'],
    ['Colors and widths', 'A palette plus any custom color, thin to thick'],
    ['Styles', 'Save a style, make it the default for new captures, import and export styles'],
    ['Undo and redo', 'Every change, every time'],
  ]},
  { id: 'redact', title: 'Hide info', line: 'Share the bug, not the customer.', img: redactAfter, alt: 'A support ticket with personal info hidden', rows: [
    ['Hide personal info', 'Emails, card numbers, IBANs, phone numbers, addresses, names and tokens, in one click'],
    ['Your own terms', 'Add the words that must never leave, like a client or a project name'],
    ['Automatic', 'Hide personal info as soon as a capture opens in the editor'],
    ['Pixelate, blur, solid', 'Three ways to cover anything by hand'],
    ['Permanent or reversible', 'Burn redactions into the file, or keep the original in your history'],
    ['On device', 'Detection runs on your Mac, nothing is uploaded'],
  ]},
  { id: 'share', title: 'Share', line: 'Ready to post.', img: background, alt: 'The Background tool with presets and sliders', rows: [
    ['Auto-balance', 'Trims empty margins and centres the content on the background', '⇧⌘B'],
    ['Backgrounds', 'Gradient presets, colors sampled from your capture, or any color'],
    ['Padding', 'Scales with the capture, or fixed and identical across a series'],
    ['Corners and shadow', 'Rounded corners and a soft shadow, adjustable'],
    ['Exact sizes', 'X 1600 × 900, LinkedIn 1200 × 627, Instagram 1080 × 1350, or your own'],
    ['Share', 'The macOS share menu, copy, or save as'],
  ]},
  { id: 'studio', title: 'Video studio', line: 'From raw take to polished demo.', img: studio, alt: 'The Video studio zoomed on a panel, with the selected zoom on the timeline', rows: [
    ['Automatic zoom', 'Follows your clicks and typing; every zoom can be moved, resized or retargeted', 'Z'],
    ['Smooth cursor', 'Redrawn smoother and larger, with click rings and subtle motion blur'],
    ['Frames', '16:9, 9:16, 1:1 or original; Fill keeps the action in view in vertical frames'],
    ['Backgrounds', 'The same presets, padding, corners and shadow as the screenshot editor'],
    ['Camera bubble', 'Recorded on its own track: move it, resize it or hide it for a moment'],
    ['Keystrokes', 'Shortcuts shown on screen; the text you type is never recorded'],
    ['Captions', 'Transcribed on your Mac, editable, burned in or saved as an .srt file'],
    ['Timeline', 'Split, trim and speed up from 1.5× to 4×, with undo for everything', 'S · R'],
    ['Export', 'MP4 up to 4K and 60 fps, or GIF, saved and copied like your captures', '⌘E'],
    ['Always editable', 'Reopen any recording from the history and change anything'],
  ]},
  { id: 'history', title: 'History', line: 'Last week’s capture. Still editable.', img: history, alt: 'The History window grouped by day', rows: [
    ['Always editable', 'Annotations stay objects: move last week’s arrow'],
    ['Search by text', 'Find a capture by the words inside it'],
    ['Edited filter', 'Show only the captures you annotated'],
    ['Combine', 'Merge several captures, stacked or side by side'],
    ['Batch actions', 'Copy, export or remove several captures at once'],
    ['Retention', 'Keep captures for a week, a month, or forever'],
  ]},
  { id: 'system', title: 'Your Mac', line: 'Native, private, yours.', img: modeShortcuts, alt: 'Settings with Capture area set to F19', rows: [
    ['Shortcuts', 'Change every one, any combo, even a function key alone'],
    ['Menu bar', 'Lives in the menu bar, opens at login if you want'],
    ['Languages', 'English, Français, Español'],
    ['Private', 'No account, no cloud, no telemetry, no network requests'],
    ['Open source', 'MIT license, the code is on GitHub'],
    ['Requirements', 'macOS 26 or later, Apple silicon and Intel'],
  ]},
];

// "What's next" comes straight from ROADMAP.md, so it never drifts from the repo.
export function roadmapSection(title: string) {
  const part = roadmap.split(/^## /m).find((s) => s.startsWith(title)) ?? '';
  return [...part.matchAll(/^- \*\*(.+?)\*\* — (.+)$/gm)].map((m) => ({ name: m[1], text: m[2] }));
}
export const next = roadmapSection('Next');
export const later = roadmapSection('Later');
