import sharp from "sharp";
const svg =
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><rect width="100" height="100" fill="#393f31"/><path d="M41 30a9 9 0 1 1 9 9v5L13 68q-2 4 3 4h68q5 0 3-4L50 44" stroke="#faf7ef" stroke-width="5" fill="none" stroke-linecap="round"/></svg>';
for (const size of [180, 192, 512])
  await sharp(Buffer.from(svg))
    .resize(size)
    .png()
    .toFile("web/public/icons/" + size + ".png");
