#!/usr/bin/env python3
"""Generate a multilingual speech fixture with an ultra-quick smoke profile and a full stress profile."""
from __future__ import annotations

import argparse
import json
import re
import shlex
import subprocess
from pathlib import Path

ENGLISH_REFERENCE = (
    "This is a controlled speech test for the subtitle application. "
    "The speaker describes a normal day and a simple plan. "
    "In the morning, the weather is clear and the streets are quiet. "
    "People leave home, travel to work, and meet their friends. "
    "Some people take the bus, while others walk or drive. "
    "The train arrives on time, and the station is easy to find. "
    "At school, students read a book and prepare a short presentation. "
    "The teacher explains the lesson slowly and answers every question. "
    "After lunch, the team checks the schedule and shares useful information. "
    "The meeting starts at three, and everyone has enough time to prepare. "
    "Please keep the subtitles in the correct order and preserve every important word. "
    "The final report should show the last spoken sentence and the full audio duration."
)

LANGUAGES = [
    {
        "key": "en",
        "label": "English",
        "voice_prefixes": ["en-us", "en"],
        "source": ENGLISH_REFERENCE,
    },
    {
        "key": "es",
        "label": "Spanish",
        "voice_prefixes": ["es"],
        "source": (
            "Esta es una prueba de voz controlada para la aplicación de subtítulos. "
            "El hablante describe un día normal y un plan sencillo. "
            "Por la mañana, el tiempo está despejado y las calles están tranquilas. "
            "La gente sale de casa, viaja al trabajo y se reúne con sus amigos. "
            "Algunas personas toman el autobús, mientras otras caminan o conducen. "
            "El tren llega a tiempo y es fácil encontrar la estación. "
            "En la escuela, los estudiantes leen un libro y preparan una presentación breve. "
            "El profesor explica la lección despacio y responde a todas las preguntas. "
            "Después del almuerzo, el equipo revisa el horario y comparte información útil. "
            "La reunión empieza a las tres y todos tienen tiempo suficiente para prepararse. "
            "Por favor, mantenga los subtítulos en el orden correcto y conserve cada palabra importante. "
            "El informe final debe mostrar la última frase hablada y la duración completa del audio."
        ),
    },
    {
        "key": "fr",
        "label": "French",
        "voice_prefixes": ["fr"],
        "source": (
            "Il s'agit d'un test vocal contrôlé pour l'application de sous-titres. "
            "Le locuteur décrit une journée normale et un plan simple. "
            "Le matin, le temps est clair et les rues sont calmes. "
            "Les gens quittent leur maison, se rendent au travail et retrouvent leurs amis. "
            "Certaines personnes prennent le bus, tandis que d'autres marchent ou conduisent. "
            "Le train arrive à l'heure et la gare est facile à trouver. "
            "À l'école, les élèves lisent un livre et préparent une courte présentation. "
            "Le professeur explique la leçon lentement et répond à chaque question. "
            "Après le déjeuner, l'équipe vérifie l'emploi du temps et partage des informations utiles. "
            "La réunion commence à trois heures et chacun a assez de temps pour se préparer. "
            "Veuillez garder les sous-titres dans le bon ordre et conserver chaque mot important. "
            "Le rapport final doit montrer la dernière phrase prononcée et la durée totale de l'audio."
        ),
    },
    {
        "key": "de",
        "label": "German",
        "voice_prefixes": ["de"],
        "source": (
            "Dies ist ein kontrollierter Sprachtest für die Untertitelanwendung. "
            "Der Sprecher beschreibt einen normalen Tag und einen einfachen Plan. "
            "Am Morgen ist das Wetter klar und die Straßen sind ruhig. "
            "Die Menschen verlassen ihr Zuhause, fahren zur Arbeit und treffen ihre Freunde. "
            "Einige Menschen nehmen den Bus, während andere zu Fuß gehen oder Auto fahren. "
            "Der Zug kommt pünktlich an und der Bahnhof ist leicht zu finden. "
            "In der Schule lesen die Schüler ein Buch und bereiten eine kurze Präsentation vor. "
            "Die Lehrerin erklärt die Lektion langsam und beantwortet jede Frage. "
            "Nach dem Mittagessen überprüft das Team den Zeitplan und teilt nützliche Informationen. "
            "Das Treffen beginnt um drei Uhr und jeder hat genug Zeit zur Vorbereitung. "
            "Bitte halten Sie die Untertitel in der richtigen Reihenfolge und bewahren Sie jedes wichtige Wort. "
            "Der Abschlussbericht soll den letzten gesprochenen Satz und die gesamte Audiodauer zeigen."
        ),
    },
    {
        "key": "it",
        "label": "Italian",
        "voice_prefixes": ["it"],
        "source": (
            "Questo è un test vocale controllato per l'applicazione dei sottotitoli. "
            "Il parlante descrive una giornata normale e un piano semplice. "
            "Al mattino, il tempo è sereno e le strade sono tranquille. "
            "Le persone escono di casa, vanno al lavoro e incontrano i loro amici. "
            "Alcune persone prendono l'autobus, mentre altre camminano o guidano. "
            "Il treno arriva in orario e la stazione è facile da trovare. "
            "A scuola, gli studenti leggono un libro e preparano una breve presentazione. "
            "L'insegnante spiega la lezione lentamente e risponde a ogni domanda. "
            "Dopo pranzo, il gruppo controlla il programma e condivide informazioni utili. "
            "La riunione inizia alle tre e tutti hanno abbastanza tempo per prepararsi. "
            "Per favore, mantieni i sottotitoli nell'ordine corretto e conserva ogni parola importante. "
            "Il rapporto finale dovrebbe mostrare l'ultima frase pronunciata e la durata completa dell'audio."
        ),
    },
    {
        "key": "hi",
        "label": "Hindi",
        "voice_prefixes": ["hi"],
        "source": (
            "यह सबटाइटल ऐप के लिए एक नियंत्रित आवाज़ परीक्षण है। "
            "वक्ता एक सामान्य दिन और एक सरल योजना का वर्णन करता है। "
            "सुबह मौसम साफ़ है और सड़कें शांत हैं। "
            "लोग घर से निकलते हैं, काम पर जाते हैं और अपने दोस्तों से मिलते हैं। "
            "कुछ लोग बस लेते हैं, जबकि दूसरे पैदल चलते हैं या गाड़ी चलाते हैं। "
            "ट्रेन समय पर आती है और स्टेशन ढूँढ़ना आसान है। "
            "स्कूल में छात्र एक किताब पढ़ते हैं और एक छोटी प्रस्तुति तैयार करते हैं। "
            "शिक्षक पाठ को धीरे समझाते हैं और हर सवाल का जवाब देते हैं। "
            "दोपहर के भोजन के बाद टीम समय-सारिणी जाँचती है और उपयोगी जानकारी साझा करती है। "
            "बैठक तीन बजे शुरू होती है और सभी के पास तैयारी के लिए पर्याप्त समय है। "
            "कृपया उपशीर्षकों को सही क्रम में रखें और हर महत्वपूर्ण शब्द सुरक्षित रखें। "
            "अंतिम रिपोर्ट में बोला गया आखिरी वाक्य और पूरी ऑडियो अवधि दिखनी चाहिए।"
        ),
    },
    {
        "key": "ar",
        "label": "Arabic",
        "voice_prefixes": ["ar"],
        "source": (
            "هذا اختبار صوتي مضبوط لتطبيق الترجمة النصية. "
            "يصف المتحدث يوما عاديا وخطة بسيطة. "
            "في الصباح يكون الطقس صحوا والشوارع هادئة. "
            "يغادر الناس منازلهم ويتجهون إلى أعمالهم ويلتقون بأصدقائهم. "
            "يستقل بعض الناس الحافلة بينما يمشي آخرون أو يقودون سياراتهم. "
            "يصل القطار في موعده ويسهل العثور على المحطة. "
            "في المدرسة يقرأ الطلاب كتابا ويعدون عرضا قصيرا. "
            "يشرح المعلم الدرس ببطء ويجيب عن كل سؤال. "
            "بعد الغداء يراجع الفريق الجدول ويتبادل المعلومات المفيدة. "
            "يبدأ الاجتماع في الساعة الثالثة ويملك الجميع وقتا كافيا للاستعداد. "
            "يرجى إبقاء الترجمة النصية بالترتيب الصحيح والحفاظ على كل كلمة مهمة. "
            "يجب أن يعرض التقرير النهائي آخر جملة منطوقة والمدة الكاملة للتسجيل."
        ),
    },
    {
        "key": "jp",
        "label": "Japanese",
        "voice_prefixes": ["jp", "ja"],
        "source": (
            "これは字幕アプリのための管理された音声テストです。"
            "話し手は普通の一日と簡単な計画について説明します。"
            "朝は天気がよく、通りは静かです。"
            "人々は家を出て、仕事に行き、友人に会います。"
            "バスに乗る人もいれば、歩いたり車を運転したりする人もいます。"
            "列車は時間どおりに到着し、駅は簡単に見つかります。"
            "学校では、生徒たちが本を読み、短い発表を準備します。"
            "先生は授業をゆっくり説明し、すべての質問に答えます。"
            "昼食の後、チームは予定を確認し、役立つ情報を共有します。"
            "会議は三時に始まり、全員に準備する時間があります。"
            "字幕を正しい順序に保ち、大切な言葉を残してください。"
            "最終報告には最後に話された文と音声全体の長さを表示します。"
        ),
    },
]

def first_sentences(value: str, count: int) -> str:
    parts = [part.strip() for part in re.findall(r"[^.!?।。！？]+[.!?।。！？]*", value) if part.strip()]
    return " ".join(parts[:count]) if parts else value


def run(command: list[str]) -> str:
    completed = subprocess.run(command, check=True, text=True, capture_output=True)
    return completed.stdout.strip()

def probe_duration(path: Path) -> float:
    value = run([
        "ffprobe", "-v", "error", "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1", str(path)
    ])
    return float(value)

def choose_voice(available_lines: list[str], prefixes: list[str]) -> str | None:
    rows: list[tuple[str, str]] = []
    for line in available_lines:
        fields = line.split()
        if len(fields) >= 5 and fields[0].isdigit():
            rows.append((fields[1].lower(), fields[1]))
    for prefix in prefixes:
        for code, original in rows:
            if code == prefix:
                return original
        for code, original in rows:
            if code.startswith(prefix + "-"):
                return original
    base = prefixes[-1].split("-")[0]
    for code, original in rows:
        if code == base or code.startswith(base + "-"):
            return original
    return None

def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--duration", type=int, default=1800)
    parser.add_argument("--quick", action="store_true", help="Create one short speech passage per available language.")
    args = parser.parse_args()

    if not args.quick and args.duration < 900:
        raise SystemExit("The long-audio fixture must be at least 15 minutes.")
    args.output.mkdir(parents=True, exist_ok=True)
    raw_dir = args.output / "tts-source"
    raw_dir.mkdir(parents=True, exist_ok=True)

    voice_lines = run(["espeak-ng", "--voices"]).splitlines()
    selected: list[dict[str, str]] = []
    for item in LANGUAGES:
        voice = choose_voice(voice_lines, item["voice_prefixes"])
        if voice:
            selected.append({**item, "voice": voice})
        else:
            print(f"SKIP {item['label']}: no eSpeak NG voice installed")

    labels = {item["key"] for item in selected}
    if "en" not in labels or len(selected) < 5:
        raise SystemExit(
            "Need English plus at least four other installed language voices; found: "
            + ", ".join(item["key"] for item in selected)
        )

    if args.quick:
        quick_reference = first_sentences(ENGLISH_REFERENCE, 5)
        for item in selected:
            item["source"] = first_sentences(item["source"], 5)
            item["english_reference"] = quick_reference

    silence = args.output / "silence.wav"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono",
        "-t", "0.45", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
        str(silence)
    ], check=True)

    speeds = [150] if args.quick else [140, 170, 105, 130]
    orders = (
        [list(range(len(selected)))]
        if args.quick
        else [
            list(range(len(selected))),
            list(reversed(range(len(selected)))),
            list(range(2, len(selected))) + list(range(2)),
            list(range(4, len(selected))) + list(range(4)),
        ]
    )

    clips: list[dict[str, object]] = []
    cycle = 0
    raw_cursor = 0.0
    while raw_cursor < (1.0 if args.quick else 900.0):
        speed = speeds[cycle % len(speeds)]
        order = orders[cycle % len(orders)]
        for item_index in order:
            item = selected[item_index]
            raw_path = raw_dir / f"cycle-{cycle + 1}-{item['key']}-raw.wav"
            normalized_path = raw_dir / f"cycle-{cycle + 1}-{item['key']}.wav"
            subprocess.run([
                "espeak-ng", "-v", item["voice"], "-s", str(speed),
                "-w", str(raw_path), item["source"]
            ], check=True)

            filters = []
            if args.quick and item_index % 3 == 1:
                filters.append("volume=0.55")
            elif args.quick and item_index % 3 == 2:
                filters.append("highpass=f=120,lowpass=f=4200")
            elif not args.quick and cycle % 4 == 2:
                filters.append("volume=0.38")
            elif not args.quick and cycle % 4 == 3:
                filters.append("highpass=f=120,lowpass=f=4200")
            command = [
                "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                "-i", str(raw_path)
            ]
            # Remove only leading/trailing synthetic silence so subtitle coverage is
            # measured against spoken audio rather than TTS encoder padding.
            # Trim only the initial encoder padding. A positive stop_periods value
            # stops the whole clip at the first natural pause inside speech.
            # The app preserves intra-sentence pauses, so keep them in the fixture too.
            filters.append(
                "silenceremove=start_periods=1:start_duration=0.05:start_threshold=-50dB"
            )
            command.extend(["-af", ",".join(filters)])
            command.extend([
                "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
                str(normalized_path)
            ])
            subprocess.run(command, check=True)

            duration = probe_duration(normalized_path)
            clips.append({
                "path": normalized_path,
                "language": item["key"],
                "language_name": item["label"],
                "english_reference": item.get("english_reference", ENGLISH_REFERENCE),
                "source_start": raw_cursor,
                "source_end": raw_cursor + duration,
            })
            raw_cursor += duration + 0.45
        cycle += 1
        if args.quick:
            break
        if cycle > 12:
            raise SystemExit("Could not create enough speech for a 30-minute fixture.")

    concat_file = args.output / "concat.txt"
    with concat_file.open("w", encoding="utf-8") as handle:
        for clip in clips:
            handle.write(f"file {shlex.quote(str(clip['path'].resolve()))}\n")
            handle.write(f"file {shlex.quote(str(silence.resolve()))}\n")

    raw_audio = args.output / "multilingual-source.wav"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "concat", "-safe", "0", "-i", str(concat_file),
        "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
        str(raw_audio)
    ], check=True)

    raw_duration = probe_duration(raw_audio)
    target_duration = raw_duration if args.quick else float(args.duration)
    tempo = raw_duration / target_duration
    if not 0.5 <= tempo <= 2.0:
        raise SystemExit(
            f"Cannot normalize {raw_duration:.1f}s to {args.duration}s with safe atempo factor {tempo:.4f}."
        )

    final_audio = args.output / "reference.wav"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-i", str(raw_audio), "-af", f"atempo={tempo:.8f}",
        "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
        str(final_audio)
    ], check=True)
    actual_duration = probe_duration(final_audio)
    scale = actual_duration / raw_duration

    manifest_segments = []
    reference_parts = []
    for clip in clips:
        manifest_segments.append({
            "language": clip["language"],
            "language_name": clip["language_name"],
            "start_seconds": round(float(clip["source_start"]) * scale, 4),
            "end_seconds": round(float(clip["source_end"]) * scale, 4),
            "english_reference": clip["english_reference"],
            "audio_file": Path(clip["path"]).relative_to(args.output).as_posix(),
        })
        reference_parts.append(str(clip["english_reference"]))

    reference_path = args.output / "reference.txt"
    reference_path.write_text("\n\n".join(reference_parts) + "\n", encoding="utf-8")

    manifest = {
        "duration_seconds": actual_duration,
        "target_duration_seconds": target_duration,
        "raw_duration_seconds": raw_duration,
        "tempo_factor": tempo,
        "languages": [{"code": item["key"], "name": item["label"], "voice": item["voice"]} for item in selected],
        "segments": manifest_segments,
        "speech_engine": "eSpeak NG synthetic voices",
    }
    (args.output / "multilingual-manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8"
    )

    video_name = "SubForge-Ultra-Quick-Multilingual-Test.mp4" if args.quick else "SubForge-30-Minute-Multilingual-Test.mp4"
    video = args.output / video_name
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "color=c=0x182334:s=640x360:r=1",
        "-i", str(final_audio), "-t", str(target_duration), "-shortest",
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "stillimage",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "96k",
        "-movflags", "+faststart", str(video)
    ], check=True)
    video_duration = probe_duration(video)

    if not (target_duration - 1.0 <= actual_duration <= target_duration + 1.0):
        raise SystemExit(f"Audio duration mismatch: {actual_duration:.3f}s")
    if not (target_duration - 1.0 <= video_duration <= target_duration + 1.0):
        raise SystemExit(f"Video duration mismatch: {video_duration:.3f}s")

    details = [
        f"Audio duration: {actual_duration:.3f} seconds",
        f"Video duration: {video_duration:.3f} seconds",
        f"Raw source duration: {raw_duration:.3f} seconds",
        f"Tempo factor: {tempo:.6f}",
        f"Language count: {len(selected)}",
        f"Languages: {', '.join(item['label'] for item in selected)}",
        f"Speech clips: {len(clips)}",
        f"Reference words: {len(reference_path.read_text(encoding='utf-8').split())}",
        "Speech engine: eSpeak NG synthetic voices",
        "Audio variations: one normal, quieter, or band-limited clip per language" if args.quick else "Audio variations: normal, faster, quieter, and band-limited",
    ]
    (args.output / "test-details.txt").write_text("\n".join(details) + "\n", encoding="utf-8")
    print("\n".join(details))

if __name__ == "__main__":
    main()
