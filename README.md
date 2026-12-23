# PicEdit

切り抜き・トリミング・レイヤー・文字入れ・色調整ができる、Mac 用のシンプルな画像エディタです。

## ダウンロード

[最新版のリリース](https://github.com/kamemamo/picedit/releases/latest) から `PicEdit-x.y.z.zip` をダウンロードして展開し、`PicEdit.app` を「アプリケーション」フォルダに入れてください。Developer ID で署名し、Apple の公証を受けているので、そのまま開けます。

- 対応：macOS 14 以降（Apple シリコン）

## できること

- **レイヤー**：画像・文字のレイヤーを重ねて、移動・拡大縮小・回転・反転。不透明度（レイヤーパネルのスライダーやサムネイルの左右ドラッグ）と描画モード
- **範囲選択**：長方形・楕円で範囲を選び、コピー・切り取り・貼り付け・消去（Mac のクリップボードで、透明部分もそのまま）
- **個人情報のマスク**（マスクツール）：隠すものを選んで、モザイク・ぼかし・塗りつぶしで隠す。四角で囲んだ所のほか、写真の人をクリックすると、その人（または頭だけ）を人の形で選べて（輪郭は Segment Anything 2.1 で取るので、くっついている人や帽子・靴まで分けて選べます）、ブラシで足したり消したりして整えられます。電話番号・メールアドレス・住所などの文字も自動で探せます。探すのは Mac の中だけで、画像はどこにも送りません。隠した所は画像そのものが書き換わり、書き出した画像や `.picedit` ファイルからは元に戻せません
- **切り抜き・トリミング**：縦横比を選んでキャンバスをトリミング、透明部分の自動トリミング、範囲をレイヤーとして切り出し
- **パース補正・レンズ補正**：四隅を合わせて建物の壁などを正面から見た長方形に（プレビューしながら調整、マテリアル用の正方形サイズも）。たる型・糸巻き型のゆがみ補正
- **文字**：フォント・サイズ・色・縁取り・影・背景、縦書き
- **色調整**：[RawLab](https://github.com/kamemamo/rawlab) と同じ色の仕組み（露出・色温度・コントラスト・ハイライト・シャドウ・彩度、8 色の HSL）、レベル補正とトーンカーブ、RawLab で作ったルックの読み込み
- **タブ**：画像や PicEdit ファイルは同じウインドウのタブで開きます
- **保存と書き出し**：レイヤーや文字を編集できるまま残す `.picedit` 形式。JPEG・PNG・TIFF・HEIC にワンクリックで書き出し（画質・倍率も選べます）。書き出した画像には、元の写真の位置情報（GPS）・撮影日時・カメラ名などは入りません

## 主なショートカット

| キー | 内容 |
|---|---|
| V / M / K / C / P / T / H | 選択 / 範囲選択 / マスク / 切り抜き / パース補正 / 文字 / 移動（手のひら） |
| ⌘N / ⌥⌘N | 新規キャンバス / クリップボードの画像の大きさで新規（画像入り） |
| ⌘O / ⇧⌘O | 開く / 画像をレイヤーとして追加 |
| ⌘S / ⇧⌘S / ⌘E | 保存 / 別名で保存 / 書き出し |
| ⌘C / ⇧⌘C / ⌘X / ⌘V | コピー / 結合してコピー / 切り取り / 貼り付け |
| ⌘A / ⌘D | すべてを選択 / 選択を解除 |
| ⌘Z / ⇧⌘Z | 元に戻す / やり直し |
| ⌘J / ⌘] / ⌘[ | レイヤーを複製 / 前面へ / 背面へ |
| ⌘+ / ⌘- / ⌘0 / ⌘1 | 拡大 / 縮小 / 全体を表示 / 100% 表示 |
| Space + ドラッグ | 表示の移動 |

## ソースからビルド

Xcode（Swift 5.10 以降）が必要です。

```bash
./build.sh            # build/PicEdit.app を作ります
open build/PicEdit.app
```

初回のビルドでは、人の輪郭を取る AI モデル（Segment Anything 2.1 Base+、約 166MB）を Apple の Hugging Face から `Models/` にダウンロードします（`scripts/fetch-models.sh`、版は固定）。

iPhone 版 PicEdit Mask（`ios/`）は、先に `scripts/fetch-models.sh small` を実行してから Xcode でビルドします（iPhone 版はアプリを軽くするため Small、約 94MB を使います）。シミュレータでは人の検出が動かないので、実機で試してください。

`scripts/release.sh` は署名・公証して配布用の zip を作るためのスクリプトです（Developer ID 証明書と `notarytool` の設定が必要です）。

`index.html` は最初に作ったブラウザ版の試作で、Mac 版の新しい機能は入っていません。

## ライセンス

[MIT License](LICENSE)。色の処理は [RawLab](https://github.com/kamemamo/rawlab)（MIT License）から移植しています。

人の輪郭を取るのに、Meta の [SAM 2.1](https://github.com/facebookresearch/sam2) を Apple が Core ML に変換した [apple/coreml-sam2.1-baseplus](https://huggingface.co/apple/coreml-sam2.1-baseplus)（Mac 版）と [apple/coreml-sam2.1-small](https://huggingface.co/apple/coreml-sam2.1-small)（iPhone 版）（Apache License 2.0）をアプリに同梱しています。表示は [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt)、ライセンスの全文は [LICENSES/Apache-2.0.txt](LICENSES/Apache-2.0.txt) にあり、アプリにも入っています（Mac 版は「PicEdit について」、iPhone 版は右上の ⓘ で見られます）。
