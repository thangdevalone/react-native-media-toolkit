# react-native-media-toolkit

Đọc bản này bằng: [English](./README.md)

---

Thư viện xử lý ảnh và video native cho React Native — cắt ảnh, cắt video, nén, và trích xuất thumbnail.  
Xây dựng trên **Nitro Modules** (JSI), dùng `AVFoundation` trên iOS và **Jetpack Media3 Transformer** trên Android. Không phụ thuộc FFmpeg.

[![npm](https://img.shields.io/npm/v/react-native-media-toolkit)](https://www.npmjs.com/package/react-native-media-toolkit)
[![license](https://img.shields.io/npm/l/react-native-media-toolkit)](LICENSE)

<p align="center">
  <a href="https://cdn.jsdelivr.net/gh/thangdevalone/react-native-media-toolkit@main/.github/media/react-native-media-toolkit.mp4"><img src=".github/images/film-preview.webp" width="800" alt="React Native Media Toolkit: cắt, crop, chia ảnh, nén, chỉnh màu và nối video, minh họa trên một clip thác nước" /></a>
  <br />
  <a href="https://cdn.jsdelivr.net/gh/thangdevalone/react-native-media-toolkit@main/.github/media/react-native-media-toolkit.mp4">Xem phim 45 giây (có tiếng)</a>
</p>

<p align="center">
  <img src=".github/images/1.png" width="200" />
  &nbsp;&nbsp;
  <img src=".github/images/2.png" width="200" />
  &nbsp;&nbsp;
  <img src=".github/images/3.png" width="200" />
</p>

---

## Tương thích

| Môi trường | Hỗ trợ |
|---|---|
| React Native CLI (New Architecture) | Có |
| Expo với Dev Client / Custom Build | Có |
| Expo Go | Không hỗ trợ (yêu cầu native build) |
| React Native | 0.75+ (bắt buộc New Architecture) |
| iOS | 15.0+ |
| Android | API 24+ (Android 7.0) / Đã hỗ trợ Android 15 (16 KB Page Size) |

> **Lưu ý Expo:** Thư viện yêu cầu native build. Không thể dùng với Expo Go.  
> Dùng `expo run:ios` hoặc `expo run:android` thay thế.

---

## Tính năng

| Tính năng | iOS | Android |
|---|---|---|
| Cắt ảnh | AVFoundation / CGImage | Bitmap |
| Nén ảnh | CGImageSource (Chống OOM) | BitmapFactory / inSampleSize |
| Lật / Xoay ảnh | CGImage / CoreGraphics | Bitmap |
| Xử lý đa tác vụ ảnh | CGImage / CoreGraphics | Bitmap |
| Cắt video theo thời gian (ms) | AVAssetExportSession | Media3 Transformer |
| Cắt vùng video (tương đối) | AVMutableVideoComposition | Media3 Presentation |
| Lật / Xoay video | AVMutableVideoComposition | Media3 Presentation |
| Cắt thời gian + cắt vùng trong 1 lần encode | AVMutableVideoComposition | Media3 Transformer |
| Xử lý đa tác vụ video | AVMutableVideoComposition | Media3 Transformer |
| Nén video | AVAssetExportSession presets | Media3 Transformer |
| Lấy thumbnail từ video | AVAssetImageGenerator | MediaMetadataRetriever |

Mọi tọa độ crop dùng **hệ tương đối (0.0–1.0)** — không phụ thuộc độ phân giải màn hình.

---

## Cài đặt

```sh
npm install react-native-media-toolkit react-native-nitro-modules
# hoặc
yarn add react-native-media-toolkit react-native-nitro-modules
```

**iOS:**
```sh
cd ios && pod install
```

**Android:** Không cần bước thêm. Gradle tự xử lý Media3.

---

## Sử dụng

```typescript
import { MediaToolkit } from 'react-native-media-toolkit';
```

### Cắt ảnh

```typescript
const result = await MediaToolkit.cropImage(imageUri, {
  x: 0.25,      // bắt buộc — offset trái so với chiều rộng ảnh (0.0–1.0)
  y: 0.25,      // bắt buộc — offset trên so với chiều cao ảnh (0.0–1.0)
  width: 0.5,   // bắt buộc — chiều rộng vùng cắt so với chiều rộng ảnh (0.0–1.0)
  height: 0.5,  // bắt buộc — chiều cao vùng cắt so với chiều cao ảnh (0.0–1.0)
  outputPath: '/custom/path/out.jpg', // tuỳ chọn
});
console.log(result.uri, result.width, result.height);
```

### Nén ảnh

```typescript
const result = await MediaToolkit.compressImage(imageUri, {
  quality: 70,       // tuỳ chọn — 0–100, mặc định 80
  maxWidth: 1080,    // tuỳ chọn — chiều rộng tối đa, giữ nguyên tỉ lệ
  maxHeight: 1920,   // tuỳ chọn — chiều cao tối đa, giữ nguyên tỉ lệ
  format: 'jpeg',    // tuỳ chọn — 'jpeg' | 'png' | 'webp', mặc định 'jpeg'
});
```

### Chia ảnh theo lưới

```typescript
const parts = await MediaToolkit.splitImage(imageUri, {
  rows: 3,
  columns: 4,
  quality: 100, // tuỳ chọn, mặc định 100 với format lossy
});

console.log(parts.length); // 12
console.log(parts[0].uri, parts[0].width, parts[0].height);
```

### Lật ảnh

```typescript
const result = await MediaToolkit.flipImage(imageUri, {
  direction: 'horizontal', // 'horizontal' | 'vertical'
});
```

### Xoay ảnh

```typescript
const result = await MediaToolkit.rotateImage(imageUri, {
  degrees: 90, // 90, 180, 270
});
```

### Xử lý đa tác vụ ảnh (Multi-transform)

Chạy nhiều thao tác trong một lần duy nhất để tiết kiệm thời gian xử lý và bộ nhớ.
```typescript
const result = await MediaToolkit.processImage(imageUri, {
  cropX: 0.1,
  cropY: 0.1,
  cropWidth: 0.8,
  cropHeight: 0.8,
  flip: 'horizontal',
  rotation: 90,
  lutUri: 'file:///.../hald_lut_64.png', // Áp dụng màu tuỳ chỉnh HALD LUT
});
```

### Cắt video theo thời gian

```typescript
const result = await MediaToolkit.trimVideo(videoUri, {
  startTime: 2000,  // thời điểm bắt đầu (milliseconds)
  endTime: 7000,    // thời điểm kết thúc (milliseconds)
});
```

### Cắt vùng video

```typescript
const result = await MediaToolkit.cropVideo(videoUri, {
  x: 0.1,
  y: 0.1,
  width: 0.8,
  height: 0.8,
});
```

### Cắt thời gian + cắt vùng trong 1 lần encode

```typescript
const result = await MediaToolkit.trimAndCropVideo(videoUri, {
  startTime: 1000,
  endTime: 8000,
  x: 0.0,
  y: 0.1,
  width: 1.0,
  height: 0.8,
});
```

> Nhanh hơn so với chạy trim và crop riêng lẻ — chỉ encode 1 lần duy nhất.

### Nén video

Bộ nén hỗ trợ hai chế độ. Dùng **một trong hai**:

**Chế độ 1 — Smart compress theo dung lượng mục tiêu** (khuyến nghị):
```typescript
const result = await MediaToolkit.compressVideo(videoUri, {
  targetSizeInMB: 8,   // bắt buộc cho chế độ này — dung lượng output mục tiêu (MB)
  minResolution: 480,  // tuỳ chọn — độ phân giải ngắn nhất tối thiểu (tự tính nếu không truyền)
  muteAudio: false,    // tuỳ chọn — loại bỏ âm thanh (mặc định false)
  width: 1280,         // tuỳ chọn — chiều rộng tối đa, giữ nguyên tỉ lệ
});
```

**Chế độ 2 — Preset chất lượng hoặc bitrate thủ công**:
```typescript
const result = await MediaToolkit.compressVideo(videoUri, {
  quality: 'medium',   // tuỳ chọn — 'low' | 'medium' | 'high' (mặc định 'medium')
  bitrate: 2_000_000,  // tuỳ chọn — bitrate thủ công (bps), ghi đè quality
  muteAudio: false,    // tuỳ chọn — loại bỏ âm thanh (mặc định false)
  width: 1280,         // tuỳ chọn — chiều rộng tối đa, giữ nguyên tỉ lệ
});
```

> **Lưu ý:** `targetSizeInMB`, `quality`, và `bitrate` đều là **tuỳ chọn** — nhưng thư viện cần ít nhất một tín hiệu để xác định bitrate. Nếu không truyền gì cả, mặc định là `quality: 'medium'` (~4 Mbps). `targetSizeInMB` có độ ưu tiên cao nhất; `bitrate` ghi đè `quality`.

### Lấy thumbnail từ video

```typescript
const thumb = await MediaToolkit.getThumbnail(videoUri, {
  timeMs: 3000,    // thời điểm lấy frame (milliseconds), mặc định 0
  quality: 85,     // 0–100, mặc định 80
  maxWidth: 720,   // chiều rộng thumbnail tối đa (không ảnh hưởng metadata trả về)
});
// thumb.uri      → file JPEG thumbnail
// thumb.width    → chiều rộng video gốc (đã xoay đúng)
// thumb.height   → chiều cao video gốc
// thumb.size     → dung lượng video gốc (bytes)
// thumb.duration → thời lượng video gốc (ms)
```

### Lật video

```typescript
const result = await MediaToolkit.flipVideo(videoUri, {
  direction: 'horizontal', // 'horizontal' | 'vertical'
});
```

### Xoay video

```typescript
const result = await MediaToolkit.rotateVideo(videoUri, {
  degrees: 90, // 90, 180, 270
});
```

### Xử lý đa tác vụ video (Multi-transform)

Chạy nhiều thao tác video trong một lần encode (trim, crop, flip, rotate).
```typescript
const result = await MediaToolkit.processVideo(videoUri, {
  startTime: 1000,
  endTime: 8000,
  cropX: 0.1,
  cropY: 0.1,
  cropWidth: 0.8,
  cropHeight: 0.8,
  flip: 'horizontal',
  rotation: 90,
  lutUri: 'http://.../hald_lut_64.png', // Áp dụng màu tuỳ chỉnh HALD LUT
});
```

### Thay đổi tốc độ video

```typescript
const result = await MediaToolkit.changeVideoSpeed(videoUri, {
  speed: 2.0, // 0.25x đến 4.0x
});
```

### Trích xuất âm thanh

Trích xuất track âm thanh từ một video và lưu dưới dạng file `m4a`.
```typescript
const audio = await MediaToolkit.extractAudio(videoUri, {});
// audio.uri -> file:///.../audio.m4a
```

### Tạo ảnh GIF xem trước (Video Preview)

Tạo ảnh động GIF xem trước từ các khung hình video 100% Native không cần FFmpeg.
```typescript
const preview = await MediaToolkit.generateVideoPreview(videoUri, {
  durationMs: 3000, // Thời lượng muốn cắt (mặc định 3000ms)
  fps: 5,           // Số khung hình trên giây (mặc định 5)
  maxWidth: 0,      // 0 = giữ chiều rộng gốc; đặt ví dụ 320 để giảm kích thước
});
```

---

## API Reference

> **Quy ước:** `Bắt buộc` = phải truyền vào. `Tuỳ chọn` = có giá trị mặc định hợp lý, có thể bỏ qua.

### `cropImage(uri, options): Promise<MediaResult>`

| Option | Kiểu | Bắt buộc | Mô tả |
|---|---|---|---|
| `x` | `number` | **Bắt buộc** | Offset trái so với chiều rộng ảnh (0.0–1.0) |
| `y` | `number` | **Bắt buộc** | Offset trên so với chiều cao ảnh (0.0–1.0) |
| `width` | `number` | **Bắt buộc** | Chiều rộng vùng cắt so với chiều rộng ảnh (0.0–1.0) |
| `height` | `number` | **Bắt buộc** | Chiều cao vùng cắt so với chiều cao ảnh (0.0–1.0) |
| `outputPath` | `string` | Tuỳ chọn | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |
| `cornerRadius` | `number \| string` | Tuỳ chọn | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `compressImage(uri, options): Promise<MediaResult>`

Tất cả options đều là tuỳ chọn. Có thể truyền object rỗng `{}` để dùng toàn bộ giá trị mặc định.

| Option | Kiểu | Mặc định | Mô tả |
|---|---|---|---|
| `quality` | `number` | `80` | Chất lượng encode JPEG/WebP (0–100) |
| `maxWidth` | `number` | gốc | Chiều rộng tối đa output (px, giữ tỉ lệ) |
| `maxHeight` | `number` | gốc | Chiều cao tối đa output (px, giữ tỉ lệ) |
| `format` | `string` | `'jpeg'` | Định dạng output: `'jpeg'` \| `'png'` \| `'webp'` |
| `outputPath` | `string` | file tạm | Đường dẫn tuyệt đối file output |
| `cornerRadius` | `number \| string` | `0` | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `splitImage(uri, options): Promise<MediaResult[]>`

Chia ảnh nguồn thành lưới `rows x columns` theo đúng pixel gốc, không resize từng mảnh. Nếu không truyền `format`, native sẽ giữ format nguồn khi hỗ trợ; trên iOS sẽ fallback sang PNG nếu format nguồn không encode lại được như WebP.

| Option | Kiểu | Bắt buộc | Mô tả |
|---|---|---|---|
| `rows` | `number` | **Bắt buộc** | Số hàng đầu ra |
| `columns` | `number` | **Bắt buộc** | Số cột đầu ra |
| `format` | `string` | Tuỳ chọn | Ép định dạng output: `'jpeg'` \| `'png'` \| `'webp'` |
| `quality` | `number` | Tuỳ chọn | Chất lượng encode lossy (0–100). Mặc định `100` |
| `outputDir` | `string` | Tuỳ chọn | Thư mục output tuyệt đối cho các tile |
| `prefix` | `string` | Tuỳ chọn | Tiền tố tên file cho các tile |

### `flipImage(uri, options): Promise<MediaResult>`
### `flipVideo(uri, options): Promise<MediaResult>`

| Option | Kiểu | Bắt buộc | Mô tả |
|---|---|---|---|
| `direction` | `string` | **Bắt buộc** | `'horizontal'` hoặc `'vertical'` |
| `outputPath` | `string` | Tuỳ chọn | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |
| `cornerRadius` | `number \| string` | Tuỳ chọn | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `rotateImage(uri, options): Promise<MediaResult>`
### `rotateVideo(uri, options): Promise<MediaResult>`

| Option | Kiểu | Bắt buộc | Mô tả |
|---|---|---|---|
| `degrees` | `number` | **Bắt buộc** | `90`, `180`, hoặc `270` |
| `outputPath` | `string` | Tuỳ chọn | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |
| `cornerRadius` | `number \| string` | Tuỳ chọn | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `processImage(uri, options): Promise<MediaResult>`

Xử lý đa tác vụ ảnh. Tất cả options đều là **tuỳ chọn**.

| Option | Kiểu | Mô tả |
|---|---|---|
| `cropX` | `number` | Offset trái so với chiều rộng ảnh (0.0–1.0) |
| `cropY` | `number` | Offset trên so với chiều cao ảnh (0.0–1.0) |
| `cropWidth` | `number` | Chiều rộng vùng cắt so với chiều rộng ảnh (0.0–1.0) |
| `cropHeight` | `number` | Chiều cao vùng cắt so với chiều cao ảnh (0.0–1.0) |
| `flip` | `string` | `'horizontal'` hoặc `'vertical'` |
| `rotation` | `number` | `90`, `180`, hoặc `270` |
| `lutUri` | `string` | Link tới ảnh HALD LUT PNG (64x64x64 - 512x512) để áp dụng filter màu tuỳ chỉnh (hỗ trợ HTTP, Local File, Asset). |
| `outputPath` | `string` | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |
| `cornerRadius` | `number \| string` | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `trimVideo(uri, options): Promise<MediaResult>`

| Option | Kiểu | Bắt buộc | Mô tả |
|---|---|---|---|
| `startTime` | `number` | **Bắt buộc** | Thời điểm bắt đầu cắt (milliseconds) |
| `endTime` | `number` | **Bắt buộc** | Thời điểm kết thúc cắt (milliseconds) |
| `outputPath` | `string` | Tuỳ chọn | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |

### `cropVideo(uri, options): Promise<MediaResult>`

Cùng hệ toạ độ tương đối với `cropImage` — tất cả giá trị trong khoảng (0.0–1.0).

| Option | Kiểu | Bắt buộc | Mô tả |
|---|---|---|---|
| `x` | `number` | **Bắt buộc** | Offset trái so với chiều rộng frame (0.0–1.0) |
| `y` | `number` | **Bắt buộc** | Offset trên so với chiều cao frame (0.0–1.0) |
| `width` | `number` | **Bắt buộc** | Chiều rộng vùng cắt so với chiều rộng frame (0.0–1.0) |
| `height` | `number` | **Bắt buộc** | Chiều cao vùng cắt so với chiều cao frame (0.0–1.0) |
| `outputPath` | `string` | Tuỳ chọn | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |
| `cornerRadius` | `number \| string` | Tuỳ chọn | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `trimAndCropVideo(uri, options): Promise<MediaResult>`

Kết hợp trim và crop trong **một lần encode duy nhất** — nhanh hơn và tránh mất chất lượng do encode 2 lần.

| Option | Kiểu | Bắt buộc | Mô tả |
|---|---|---|---|
| `startTime` | `number` | **Bắt buộc** | Thời điểm bắt đầu cắt (milliseconds) |
| `endTime` | `number` | **Bắt buộc** | Thời điểm kết thúc cắt (milliseconds) |
| `x` | `number` | **Bắt buộc** | Offset trái vùng cắt so với chiều rộng frame (0.0–1.0) |
| `y` | `number` | **Bắt buộc** | Offset trên vùng cắt so với chiều cao frame (0.0–1.0) |
| `width` | `number` | **Bắt buộc** | Chiều rộng vùng cắt so với chiều rộng frame (0.0–1.0) |
| `height` | `number` | **Bắt buộc** | Chiều cao vùng cắt so với chiều cao frame (0.0–1.0) |
| `outputPath` | `string` | Tuỳ chọn | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |
| `cornerRadius` | `number \| string` | Tuỳ chọn | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `processVideo(uri, options): Promise<MediaResult>`

Xử lý đa tác vụ video trong một lần duy nhất (trim, crop, flip, rotate). Tất cả options đều là **tuỳ chọn**.

| Option | Kiểu | Mô tả |
|---|---|---|
| `startTime` | `number` | Thời điểm bắt đầu cắt (milliseconds) |
| `endTime` | `number` | Thời điểm kết thúc cắt (milliseconds) |
| `cropX` | `number` | Offset trái vùng cắt so với chiều rộng frame (0.0–1.0) |
| `cropY` | `number` | Offset trên vùng cắt so với chiều cao frame (0.0–1.0) |
| `cropWidth` | `number` | Chiều rộng vùng cắt so với chiều rộng frame (0.0–1.0) |
| `cropHeight` | `number` | Chiều cao vùng cắt so với chiều cao frame (0.0–1.0) |
| `flip` | `string` | `'horizontal'` hoặc `'vertical'` |
| `rotation` | `number` | `90`, `180`, hoặc `270` |
| `lutUri` | `string` | Link tới ảnh HALD LUT PNG (64x64x64 - 512x512) để áp dụng filter màu tuỳ chỉnh (hỗ trợ HTTP, Local File, Asset). |
| `outputPath` | `string` | Đường dẫn tuyệt đối file output. Mặc định là file tạm. |
| `cornerRadius` | `number \| string` | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `compressVideo(uri, options): Promise<MediaResult>`

Tất cả options đều **tuỳ chọn**. Thứ tự ưu tiên xác định bitrate như sau:

1. **`targetSizeInMB`** → smart-compress: tính bitrate và độ phân giải tối ưu từ duration + dung lượng mục tiêu *(ưu tiên cao nhất)*
2. **`bitrate`** → bitrate thủ công *(ghi đè `quality`)*
3. **`quality`** → preset: `low` ≈ 1 Mbps · `medium` ≈ 4 Mbps · `high` ≈ 8 Mbps *(mặc định)*

Nếu không truyền gì cả, thư viện mặc định dùng `quality: 'medium'`.

| Tuỳ chọn | Kiểu | Mặc định | Mô tả |
|---|---|---|---|
| `targetSizeInMB` | `number` | — | **Tuỳ chọn.** Dung lượng output mục tiêu (MB). Khi đặt, ghi đè `quality` và `bitrate`. |
| `minResolution` | `number` | tự tính | **Tuỳ chọn.** Độ phân giải cạnh ngắn tối thiểu (px) khi dùng `targetSizeInMB`. Tránh downscale quá mức. Khi không truyền, tự tính dựa trên resolution gốc (≈33% gốc, tối thiểu 240p). |
| `quality` | `string` | `'medium'` | **Tuỳ chọn.** Preset: `'low'` \| `'medium'` \| `'high'`. Bị bỏ qua nếu có `targetSizeInMB` hoặc `bitrate`. |
| `bitrate` | `number` | — | **Tuỳ chọn.** Bitrate mục tiêu (bps). Ghi đè `quality`; bị bỏ qua nếu có `targetSizeInMB`. |
| `width` | `number` | gốc | **Tuỳ chọn.** Chiều rộng tối đa output (px, giữ tỉ lệ). |
| `muteAudio` | `boolean` | `false` | **Tuỳ chọn.** Loại bỏ track âm thanh khỏi output. |
| `outputPath` | `string` | file tạm | **Tuỳ chọn.** Đường dẫn tuyệt đối file output. |

### `getThumbnail(uri, options?): Promise<ThumbnailResult>`

`options` hoàn toàn là tuỳ chọn — có thể không truyền để lấy JPEG full-res tại thời điểm 0.

| Option | Kiểu | Mặc định | Mô tả |
|---|---|---|---|
| `timeMs` | `number` | `0` | Thời điểm lấy frame (milliseconds) |
| `quality` | `number` | `80` | Chất lượng JPEG output (0–100) |
| `maxWidth` | `number` | gốc | Chiều rộng thumbnail tối đa (px, giữ tỉ lệ) |
| `outputPath` | `string` | file tạm | Đường dẫn tuyệt đối file JPEG output |
| `cornerRadius` | `number \| string` | `0` | Bo góc bằng px hoặc % (VD: "50%"). 100% tạo thành hình tròn. |

### `changeVideoSpeed(uri, options): Promise<MediaResult>`

| Option | Kiểu | Mặc định | Mô tả |
|---|---|---|---|
| `speed` | `number` | **Bắt buộc** | Hệ số nhân tốc độ (ví dụ: 0.5 là nửa tốc độ, 2.0 là nhân đôi tốc độ). Hỗ trợ từ 0.25 đến 4.0. |
| `outputPath` | `string` | file tạm | **Tuỳ chọn.** Đường dẫn tuyệt đối file output. |

### `extractAudio(uri, options): Promise<MediaResult>`

| Option | Kiểu | Mặc định | Mô tả |
|---|---|---|---|
| `outputPath` | `string` | file tạm | **Tuỳ chọn.** Đường dẫn tuyệt đối file âm thanh `.m4a` output. |

### `generateVideoPreview(uri, options): Promise<MediaResult>`

Tạo ảnh GIF động 100% Native.

| Option | Kiểu | Mặc định | Mô tả |
|---|---|---|---|
| `fps` | `number` | `5` | **Tuỳ chọn.** Số khung hình trên giây (Frames per second). |
| `durationMs` | `number` | `3000` | **Tuỳ chọn.** Khoảng thời gian muốn trích xuất tính từ đầu video (milliseconds). |
| `maxWidth` | `number` | `0` | **Tuỳ chọn.** Chiều rộng tối đa của ảnh xuất ra (giữ nguyên tỉ lệ gốc). Dùng `0` để giữ kích thước gốc. |
| `quality` | `number` | `80` | **Tuỳ chọn.** Chất lượng ảnh 0-100 (được ánh xạ tự động vào cấu hình encoder nội bộ). |
| `outputPath` | `string` | file tạm | **Tuỳ chọn.** Đường dẫn tuyệt đối file `.gif` output. |

### `getMediaMetadata(uri): Promise<MediaMetadata>`

Trích xuất siêu dữ liệu (Metadata) đồng nhất và nhanh chóng. Với ảnh, hàm sẽ lấy sâu vào các thẻ EXIF/TIFF/GPS. Với video, hàm sẽ lấy kích thước track, thông tin định vị và thông tin khởi tạo hoàn toàn Native.

* Không cần tham số `options`. Tự động nhận diện định dạng file (ảnh/video).

### Kiểu trả về

```typescript
interface MediaResult {
  uri: string;      // file:// URI của file output
  size: number;     // kích thước file (bytes)
  width: number;    // chiều rộng output (pixels)
  height: number;   // chiều cao output (pixels)
  duration: number; // thời lượng (ms, bằng 0 với ảnh)
  mime: string;     // MIME type, ví dụ 'video/mp4'
}

interface MediaMetadata {
  type: string;     // 'image' | 'video'
  width: number;
  height: number;
  size: number;
  duration: number; // bằng 0 với ảnh
  mime: string;
  make?: string;    // Hãng máy ảnh (ví dụ: Apple)
  model?: string;   // Dòng máy ảnh
  datetime?: string;
  location?: { latitude: number; longitude: number };
  
  // Dành riêng cho ảnh (EXIF)
  aperture?: number;     // Khẩu độ
  exposureTime?: number; // Thời gian phơi sáng
  iso?: number;          // ISO
  focalLength?: number;  // Tiêu cự
}

interface ThumbnailResult {
  uri: string;      // file:// URI của file JPEG thumbnail
  size: number;     // dung lượng video gốc (bytes)
  width: number;    // chiều rộng video gốc (pixels, đã xoay đúng)
  height: number;   // chiều cao video gốc (pixels, đã xoay đúng)
  duration: number; // thời lượng video gốc (milliseconds)
}
```

> **Lưu ý:** `width`, `height`, `size` và `duration` trong `ThumbnailResult` là **metadata của video gốc** — không phải của thumbnail. Điều này giúp `getThumbnail` trở thành cách nhẹ nhất để đọc thông tin video mà không cần xử lý file.

---

## Hỗ trợ PhotoKit & Thư viện ảnh (`ph://`) (iOS)

`react-native-media-toolkit` hỗ trợ trực tiếp các URI dạng `ph://<localIdentifier>` trên iOS cho toàn bộ các hàm xử lý video và ảnh (`trimVideo`, `cropVideo`, `compressVideo`, `concatVideos`, `getThumbnail`, `getMediaMetadata`, `compressImage`, `splitImage`, v.v.).

### Lưu ý về Sandbox và đường dẫn DCIM trên iOS
Trên iOS, các đường dẫn file gốc trong `/var/mobile/Media/DCIM/...` (thường được các thư viện như `expo-media-library` trả về dưới dạng `localUri`, đôi khi gắn kèm fragment base64 `#...`) **không thể** được giải mã trực tiếp bởi `AVURLAsset` trong process ứng dụng do cơ chế bảo mật sandbox của Apple (`tracksError = The file couldn't be opened because you don't have permission to view it`).

Để làm việc với video và ảnh từ thư viện thiết bị:
1. **Sử dụng `ph://<localIdentifier>`:** Truyền trực tiếp identifier của asset (ví dụ `ph://ED7AC36B-A150-4C38-BB8C-B6D696F69B2C/L0/001` hoặc `ph://<id>`). Thư viện sẽ tự động giải quyết asset thông qua PhotoKit (`PHImageManager.requestAVAsset` / `requestImageDataAndOrientation`). Hãy đảm bảo `Info.plist` đã khai báo quyền `NSPhotoLibraryUsageDescription`.
2. **Hoặc sao chép vào sandbox ứng dụng:** Nếu bạn chỉ có đường dẫn file DCIM gốc, hãy sao chép file vào thư mục sandbox của app (ví dụ `cacheDirectory` / `documentDirectory`) trước khi truyền vào hàm xử lý. (Các thư viện như `expo-image-picker` đã thực hiện việc copy này tự động).

---

## UI tuỳ chỉnh

Thư viện này là **headless** — chỉ cung cấp logic xử lý native, không có UI đi kèm.  
Bạn hoàn toàn tự do xây dựng bất kỳ UI nào phù hợp với thiết kế ứng dụng: trim timeline, crop overlay, thanh tiến trình, v.v.

File `example/src/App.tsx` chứa các ví dụ tham khảo:
- `VideoTrimBar` — thanh timeline với 2 handle và dải thumbnail
- `CropOverlay` — khung cắt kéo được với 4 góc resize

Bạn có thể copy các component này vào project và tuỳ chỉnh theo nhu cầu.

---

## Hiệu năng

Thư viện được thiết kế theo hai nguyên tắc: tránh công việc không cần thiết và luôn ở trên native thread.

### Không có bridge overhead

Mọi lệnh gọi API đều qua **JSI (JavaScript Interface)** thông qua Nitro Modules. Không có JSON serialization giữa JS và native — đây là lời gọi hàm C++ trực tiếp. Điều này loại bỏ bottleneck chính của kiến trúc Bridge cũ.

### Trim không cần re-encode

`trimVideo` dùng `AVAssetExportPresetPassthrough` trên iOS và cắt theo keyframe trên Android. Bitstream được copy nguyên vẹn — không decode, không re-encode. Video 30 giây trim xong trong dưới 1 giây, bất kể độ phân giải.

### Trim + crop trong 1 lần encode

Nếu gọi `trimVideo` rồi `cropVideo` riêng lẻ = 2 lần encode đầy đủ: decode → encode → decode → encode. `trimAndCropVideo` thực hiện cả hai trong 1 session: decode → encode 1 lần duy nhất. Giảm một nửa thời gian xử lý và tránh mất chất lượng do encode 2 lần.

### Tối ưu bộ nhớ xử lý ảnh (Chống OOM)

Việc xử lý ảnh độ phân giải cao (ví dụ gốc 40MP+) thường gây ra lỗi Out-Of-Memory (OOM) do nạp toàn bộ mảng pixel vào RAM. Thư viện này sử dụng kỹ thuật **Load-Time Downsampling**:
- **Android:** Sử dụng `BitmapFactory.Options.inSampleSize` để subsample (giảm kích thước) ảnh trực tiếp ở vòng đời decoder trước khi khởi tạo `Bitmap` object lên RAM.
- **iOS:** Sử dụng `CGImageSourceCreateThumbnailAtIndex` gọi trực tiếp xuống framework `ImageIO` để decode và downscale file, bỏ qua hoàn toàn bước cấp phát buffer ảnh gốc.

### Nén Video theo dung lượng mục tiêu (Smart Compress)

Hàm `compressVideo` hỗ trợ chiến lược encode động thông qua tham số `targetSizeInMB`. Khi được cài đặt, framework sẽ:
- Tính toán `bitrate` đầu ra dựa trên thời lượng (`duration`) tiêu chuẩn của media.
- Thay đổi động độ phân giải thu được, giới hạn chạm đáy bởi `minResolution` (hoặc tự tính khi không truyền) nhằm giữ lại mật độ chi tiết (pixel density) ở những dải bitrate thấp.
- Hỗ trợ loại bỏ track âm thanh qua `muteAudio` nhằm dồn toàn bộ phần băng thông cho luồng video.

### So sánh với các thư viện phổ biến

| Thư viện | Engine Native | JS Bridge | Hỗ trợ Ảnh | Hỗ trợ Video | Trim không re-encode | Xử lý đa tác vụ (1-pass) |
|---|---|---|---|---|---|---|
| **react-native-media-toolkit** | AVFoundation / Media3 | **JSI (Nitro)** | **Có** (Chống OOM) | **Có** | **Có** | **Có** |
| `react-native-compressor` | Custom AVFoundation / MediaCodec | Bridge | Có | Có | Không | Không |
| `react-native-video-trim` | FFmpegKit (+30MB size) | Bridge | Không | Có (Kèm UI) | Có | Có |

---

## Kiến trúc

```
react-native-media-toolkit/
├── src/
│   ├── MediaToolkit.nitro.ts   Nitro HybridObject spec + TypeScript types
│   └── index.ts                Public JS/TS API
├── ios/
│   ├── HybridMediaToolkit.swift    Nitro entry point (Swift)
│   ├── ImageProcessor.swift        CGImage crop và compress
│   ├── VideoProcessor.swift        AVFoundation trim, crop, compress, thumbnail
│   └── MediaToolkitErrors.swift    Định nghĩa lỗi
├── android/
│   └── src/main/java/com/mediatoolkit/
│       ├── HybridMediaToolkit.kt     Nitro entry point (Kotlin)
│       ├── ImageProcessor.kt         Bitmap crop và compress
│       ├── VideoProcessor.kt         Media3 trim, crop, compress, thumbnail
│       └── MediaToolkitException.kt  Định nghĩa lỗi
├── nitrogen/                    File C++ và Swift/Kotlin bridge sinh tự động
└── example/                     App demo (Expo Dev Client)
```

---

## Đóng góp

Xem [CONTRIBUTING.md](./CONTRIBUTING.md) — [English](./CONTRIBUTING.md) | [Tiếng Việt](./CONTRIBUTING.vi.md)

## Giấy phép

MIT — xem [LICENSE](LICENSE)

## Tác giả

**thangdevalone** — quangthangvtlg@gmail.com  
GitHub: [https://github.com/thangdevalone](https://github.com/thangdevalone)
