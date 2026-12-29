import Foundation
@testable import PairxChatCore

/// The tests' own apps, since the demonstration has only Pairx's official ones (DemoAppsCatalog): a queue that keeps the
/// order in a shared log, and a quiz that keeps the best score in its private store. Both use the bridge real apps use.
enum TestApps {
    static let queueID = "DemoQueue0000000000000"
    static let quizID = "DemoQuiz00000000000000"

    static let entries: [DemoAppsCatalog.Entry] = {
        DemoAppsCatalog.remember(id: queueID, name: "Очередь на сдачу")
        DemoAppsCatalog.remember(id: quizID, name: "Тренажёр")
        return [
            .init(id: queueID, name: "Очередь на сдачу", description: "Очередь на защиту лабораторных", html: queueHTML, stores: ["queue": "log"],
                  slug: "lab_queue", summary: "Очередь на защиту лабораторных: кто за кем, видно всей группе", category: "study"),
            .init(id: quizID, name: "Тренажёр", description: "Пять вопросов перед экзаменом", html: quizHTML, stores: [:],
                  slug: "exam_quiz", summary: "Пять вопросов перед экзаменом и лучший результат", category: "study"),
        ]
    }()

    static func entry(_ id: String) -> DemoAppsCatalog.Entry? { entries.first { $0.id == id } }

    /// The demonstration's apps service with these apps instead of the bundled official ones.
    static func backend() -> DemoAppsBackend { DemoAppsBackend(catalog: entries, official: []) }

    static let style = """
    <style>
    :root { color-scheme: light dark; --bg: #fff; --text: #111; --muted: #6b6b70; --card: #f2f2f7; --accent: #2f6bf6; }
    @media (prefers-color-scheme: dark) { :root { --bg: #000; --text: #f2f2f7; --muted: #98989f; --card: #1c1c1e; --accent: #4c8dff; } }
    body { margin: 0; padding: 16px; font: 17px -apple-system, system-ui; background: var(--bg); color: var(--text); }
    h1 { font-size: 22px; margin: 4px 0 12px; } .muted { color: var(--muted); font-size: 15px; }
    .card { background: var(--card); border-radius: 14px; padding: 12px 14px; margin: 8px 0; display: flex; justify-content: space-between; }
    button { font: inherit; border: 0; border-radius: 14px; padding: 14px; width: 100%; background: var(--accent); color: #fff; margin-top: 12px; }
    button.secondary { background: var(--card); color: var(--accent); }
    </style>
    """

    static let queueHTML = """
    <!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Очередь на сдачу</title>
    <script type="application/pairx+json">{"stores": {"queue": {"type": "log"}}}</script>\(style)</head>
    <body><h1>Сдача лабы №3</h1><p class="muted">Порядок ставит сервер Pairx — его не подкрутить.</p><div id="list"></div>
    <button id="join">Встать в очередь</button><button id="leave" class="secondary" hidden>Выйти из очереди</button>
    <script>
    let me = null, entries = [];
    const list = document.getElementById('list');
    function render() {
      const active = entries.filter(e => !e.retracted && e.value === 'join');
      list.innerHTML = active.length ? '' : '<p class="muted">Пока никого. Будьте первым.</p>';
      active.forEach((e, i) => {
        const row = document.createElement('div'); row.className = 'card';
        row.textContent = (i + 1) + '. ' + (e.user === me ? 'Вы' : 'Участник ' + e.user.slice(0, 4));
        list.appendChild(row);
      });
      const mine = active.find(e => e.user === me);
      document.getElementById('join').hidden = !!mine;
      document.getElementById('leave').hidden = !mine;
    }
    function apply(changes) {
      for (const c of changes) {
        if (c.op === 'log' && c.store === 'queue') entries.push({ entry: c.entry, user: c.user, value: c.value, retracted: false });
        if (c.op === 'retract') { const e = entries.find(x => x.entry === c.entry); if (e) e.retracted = true; }
      }
      render();
    }
    async function load() {
      const snapshot = await pairx.call('storage.snapshot');
      entries = (snapshot.stores.queue && snapshot.stores.queue.entries) || [];
      render();
    }
    document.getElementById('join').onclick = () => pairx.call('storage.write', { op: 'log.append', store: 'queue', value: 'join' });
    document.getElementById('leave').onclick = () => {
      const mine = entries.find(e => e.user === me && !e.retracted && e.value === 'join');
      if (mine) pairx.call('storage.write', { op: 'log.retract', store: 'queue', entry: mine.entry });
    };
    pairx.on('storage.changed', d => apply(d.changes));
    pairx.on('storage.reset', load);
    (async () => { me = (await pairx.call('user.get')).id; await load(); pairx.call('app.ready'); })();
    </script></body></html>
    """

    static let quizHTML = """
    <!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Тренажёр</title>\(style)</head>
    <body><h1 id="q"></h1><div id="answers"></div><p class="muted" id="score"></p>
    <script>
    const questions = [['2 + 2', ['3', '4', '5'], 1], ['Столица Франции', ['Лион', 'Париж', 'Ницца'], 1], ['7 × 8', ['54', '56', '58'], 1],
                       ['H₂O — это', ['вода', 'соль', 'спирт'], 0], ['Корень из 81', ['8', '9', '7'], 1]];
    let index = 0, right = 0;
    const best = () => Number(localStorage.getItem('best') || 0);
    function show() {
      const answers = document.getElementById('answers'); answers.innerHTML = '';
      document.getElementById('score').textContent = 'Лучший результат: ' + best() + ' из ' + questions.length;
      if (index === questions.length) {
        if (right > best()) localStorage.setItem('best', String(right));
        document.getElementById('q').textContent = 'Верно ' + right + ' из ' + questions.length;
        const again = document.createElement('button'); again.textContent = 'Ещё раз';
        again.onclick = () => { index = 0; right = 0; show(); }; answers.appendChild(again);
        return;
      }
      const [question, options, correct] = questions[index];
      document.getElementById('q').textContent = question;
      options.forEach((text, i) => {
        const b = document.createElement('button'); b.className = 'secondary'; b.textContent = text;
        b.onclick = () => { if (i === correct) right++; index++; show(); }; answers.appendChild(b);
      });
    }
    show(); pairx.call('app.ready');
    </script></body></html>
    """
}
