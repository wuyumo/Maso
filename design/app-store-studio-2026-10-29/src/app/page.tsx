import { ScreenshotEditor } from "@/components/editor/screenshot-editor";

export default async function Page({searchParams}: {searchParams: Promise<{releaseExport?: string}>}) {
  const params = await searchParams;
  return <ScreenshotEditor releaseExport={params.releaseExport === "all"} />;
}
