# Komoriuta-Reader

<img src="docs/icon.png" width="320" alt="アイコン">

[Kavita](https://www.kavitareader.com/) に置いた本（PDF や画像の ZIP／CBZ）を、Apple TV で読み上げる tvOS アプリです。寝る前の読み聞かせ用に作りました。

![トップシェルフ](docs/topshelf.png)

## できること

- Kavita のライブラリ・シリーズを一覧して選ぶ
- ページ画像を端末内で OCR（Vision）して文章を取り出し、読み上げる
- 読み上げ音声は [VOICEVOX](https://voicevox.hiroshiba.jp/) エンジン、または tvOS 標準の音声
  - キャラクター・スタイル、話速、抑揚、音量、文と文の間を設定可能
- 読んだ位置を端末と Kavita の両方に保存し、続きから再開
- 「最初から読み上げ」
- プレイリスト（シャッフル対応）
- 読み上げ中の文章表示、30 秒後に画面を自動で暗くする設定

## 必要なもの

- tvOS 18 以降の Apple TV
- Kavita サーバーと、その API キー（Kavita のユーザー設定 → API Key で発行）
- VOICEVOX を使う場合：同じネットワーク内で動いている VOICEVOX エンジン
  （例：Mac で `run --host 0.0.0.0` として起動）
- ビルドに Xcode

## ビルド

1. `Support/Local.xcconfig.example` を `Support/Local.xcconfig` にコピーし、必要なら次を書き換えます（どれも空のままでも動きます）。
   - `DEVELOPMENT_TEAM`：Xcode から実機に入れる場合のチーム ID
   - `KY_DEFAULT_SERVER_URL` / `KY_DEFAULT_VOICEVOX_URL`：設定画面の初期値
2. `KavitaYomiage.xcodeproj` を開いてビルドします。

署名なし IPA を作って atvloadly などで入れる場合：

```sh
xcodebuild -project KavitaYomiage.xcodeproj -scheme KavitaYomiage -configuration Release \
  -destination 'generic/platform=tvOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
mkdir -p Payload && cp -R build/Build/Products/Release-appletvos/KavitaYomiage.app Payload/
zip -qry Komoriuta-Reader.ipa Payload
```

## 初回設定

アプリの「設定」で Kavita の URL と API キーを入力します。API キーは端末のキーチェーンに保存されます。

## 注意

- VOICEVOX の音声を使う場合は、各キャラクターの利用規約に従ってください（音声を公開する場合はクレジット表記が必要です）。
- 本の内容は端末内で OCR され、VOICEVOX エンジンにだけ送られます。

## ライセンス

[MIT License](LICENSE)

VOICEVOX・Kavita はそれぞれの作者のソフトウェアで、このリポジトリには含まれていません。
