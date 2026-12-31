/** How many pixels a picture has, by what its first bytes say. Null for a kind that isn't known here. */
export function pixelsOf(bytes: Uint8Array): number | null {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const says = (at: number, text: string) => [...text].every((sign, i) => bytes[at + i] === sign.charCodeAt(0));
  try {
    if (says(1, "PNG")) return view.getUint32(16) * view.getUint32(20);
    if (says(0, "GIF8")) return view.getUint16(6, true) * view.getUint16(8, true);
    if (says(0, "RIFF") && says(8, "WEBP")) {
      const three = (at: number) => view.getUint16(at, true) + view.getUint8(at + 2) * 65_536;
      if (says(12, "VP8X")) return (three(24) + 1) * (three(27) + 1);
      if (says(12, "VP8L")) return ((view.getUint32(21, true) & 0x3fff) + 1) * (((view.getUint32(21, true) >>> 14) & 0x3fff) + 1);
      return says(12, "VP8 ") ? (view.getUint16(26, true) & 0x3fff) * (view.getUint16(28, true) & 0x3fff) : null;
    }
    return bytes[0] === 0xff && bytes[1] === 0xd8 ? pixelsOfJpeg(view) : null;
  } catch (error) {
    // It ends too early.
    if (error instanceof RangeError) return null;
    throw error;
  }
}

/** A JPEG is a row of segments. The first that starts a frame says how large it is. */
function pixelsOfJpeg(view: DataView): number | null {
  for (let at = 2; ;) {
    if (view.getUint8(at) !== 0xff) return null;
    const kind = view.getUint8(at + 1);
    // Any number of these may stand before a segment.
    if (kind === 0xff) at++;
    else if (kind >= 0xc0 && kind <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(kind)) return view.getUint16(at + 5) * view.getUint16(at + 7);
    else at += 2 + view.getUint16(at + 2);
  }
}
