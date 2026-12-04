// Build-time adapter for the pinned compatibility model. The JS context has no host callbacks.
import { analyzeDiscoveryResult, type OkfDiscoveryLike } from "../../src/features/okf/fromDiscovery";
import { presentOkfReviewSurface } from "../../src/features/okf/okfReviewSurface";
import { getOkfScaffoldTemplate } from "../../src/features/okf/okfScaffoldTemplates";
import { formatOkfFindingMessage, formatOkfSurfaceStatus, formatOkfTruncationMessage, getOkfReviewCopy } from "../../src/lib/locale/okfReview";
import type { MenuLanguage } from "../../src/types";

export function review(discovery: OkfDiscoveryLike, language: MenuLanguage): string {
  for (const file of discovery.files) file.content ??= null;
  const result = analyzeDiscoveryResult(discovery);
  const surface = presentOkfReviewSurface(result, { groupLimit: 1000 });
  const copy = getOkfReviewCopy(language);
  const lines = [copy.diskSnapshotNote, formatOkfSurfaceStatus(copy, surface, language)];
  if (result.truncated) lines.push(formatOkfTruncationMessage(copy, result.truncationReason, language));
  if (result.findingsTruncated) lines.push(copy.findingsTruncated);
  for (const [heading, findings] of [
    [copy.requiredHeading, surface.requiredFindings],
    [copy.conversionHeading, surface.conversionFindings],
    [copy.improvementHeading, surface.improvementFindings],
    [copy.infoHeading, surface.infoFindings],
  ] as const) {
    if (!findings.length) continue;
    lines.push("", heading);
    for (const finding of findings) lines.push(finding.relativePath + " — " + formatOkfFindingMessage(copy, finding));
  }
  if (result.files.length) lines.push("", copy.filesHeading, ...result.files.map(f => f.relativePath));
  return lines.join("\n");
}

export function scaffold(id: "minimal" | "book-like"): string {
  return JSON.stringify(getOkfScaffoldTemplate(id));
}
