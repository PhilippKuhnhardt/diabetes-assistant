import { describe, expect, it } from "vitest";
import { pastedImages } from "../../web/ui/media.ts";

// A clipboard as the paste event hands it over: Safari fills either files or items.
function clipboard(files: File[], items: { kind: string; type: string; file: File | null }[] = []): DataTransfer {
  return {
    files: files as unknown as FileList,
    items: items.map(item => ({ kind: item.kind, type: item.type, getAsFile: () => item.file })),
  } as unknown as DataTransfer;
}

const photo = new File(["x"], "image.png", { type: "image/png" });

describe("pastedImages", () => {
  it("takes pasted image files", () => {
    expect(pastedImages(clipboard([photo, new File(["t"], "a.txt", { type: "text/plain" })]))).toEqual([photo]);
  });

  it("falls back to file items when files is empty", () => {
    const found = pastedImages(
      clipboard(
        [],
        [
          { kind: "string", type: "text/plain", file: null },
          { kind: "file", type: "image/jpeg", file: photo },
        ],
      ),
    );
    expect(found).toEqual([photo]);
  });

  it("finds nothing in pasted text", () => {
    expect(pastedImages(clipboard([], [{ kind: "string", type: "text/plain", file: null }]))).toEqual([]);
    expect(pastedImages(null)).toEqual([]);
  });
});
