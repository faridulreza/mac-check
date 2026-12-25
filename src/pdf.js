// Runs in osascript (JavaScript for Automation), which every Mac has: text report in, PDF out.
ObjC.import('AppKit');
function run(a) {
  const lines = $.NSString.stringWithContentsOfFileEncodingError(a[0], 4, null).js.split('\n');
  const font = $.NSFont.fontWithNameSize('Menlo', 10), bold = $.NSFont.fontWithNameSize('Menlo-Bold', 10);
  const rgb = (r, g, b) => $.NSColor.colorWithSRGBRedGreenBlueAlpha(r, g, b, 1);
  const black = rgb(.1, .1, .1), green = rgb(.1, .5, .2), red = rgb(.8, .1, .1), amber = rgb(.7, .4, 0);
  const v = $.NSTextView.alloc.initWithFrame($.NSMakeRect(0, 0, 640, 100));
  v.setTextContainerInset($.NSMakeSize(24, 24)); v.setDrawsBackground(true); v.setBackgroundColor($.NSColor.whiteColor);
  v.setString(lines.join('\n'));
  let at = 0;
  for (const l of lines) {
    let c = black, f = font;
    if (/✗|^  (STOP|POOR|RED FLAGS)/.test(l)) c = red; else if (/^    !|^  (Battery|Display|Locks|macOS) +!|^  (ASK|WORN|NOT ENOUGH)/.test(l)) c = amber;
    else if (/✓|^  (LOOKS GOOD|CHECKS PASSED)/.test(l)) c = green;
    if (/^  (MAC-CHECK|LOOKS GOOD|STOP|ASK FIRST|POOR COND|WORN:|NOT ENOUGH)|^  [A-Z][A-Z -]+( \(.*)?$/.test(l)) f = bold;
    const range = $.NSMakeRange(at, l.length); at += l.length + 1;
    v.setFontRange(f, range); v.setTextColorRange(c, range);
  }
  v.layoutManager.ensureLayoutForTextContainer(v.textContainer);
  const h = v.layoutManager.usedRectForTextContainer(v.textContainer).size.height + 48;
  v.setFrame($.NSMakeRect(0, 0, 640, h));
  if (!v.dataWithPDFInsideRect(v.bounds).writeToFileAtomically(a[1], true)) throw new Error('cannot write');
}
