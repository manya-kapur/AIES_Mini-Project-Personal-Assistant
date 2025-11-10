import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:url_launcher/url_launcher.dart';
import 'package:permission_handler/permission_handler.dart';
0
/// ===== HYBRID LLM (in-app) =====
/// Fill either or both keys. Leave empty for offline stub.
const String GEMINI_API_KEY = 'AIzaSyARgH6fhUm9FZbUuxqznX39kDYvyRN15bE'; // e.g. AIza...
const String OPENAI_API_KEY = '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'; // e.g. sk-...
const String GEMINI_MODEL = 'gemini-1.5-flash-latest';
const String OPENAI_MODEL = 'gpt-4o-mini';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    const purple = Color(0xFF6D28D9);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Voice Native',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: purple),
        scaffoldBackgroundColor: const Color(0xFFF5F3FF),
        snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

enum Sender { me, ai, system }

class ChatMessage {
  final String id;
  final Sender sender;
  final String text;
  final DateTime time;
  ChatMessage({required this.id, required this.sender, required this.text, DateTime? time})
      : time = time ?? DateTime.now();
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  // ---- Speech ----
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _speechAvailable = false;
  bool _listening = false;
  Timer? _listenTimeout; // safety timeout

  // ---- UI/State ----
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<ChatMessage> _messages = <ChatMessage>[];
  final Set<String> _expanded = {};
  String _status = 'Ready';
  String _heard = '—';
  bool _isSending = false;

  // rotating hint
  final List<String> _hints = const [
    'Ask anything… e.g., what is the capital of japan',
    'Try: call manya · whatsapp alok hi',
    'Say: remind me to drink water in 2 minutes',
  ];
  int _hintIndex = 0;
  Timer? _hintTimer;

  // mic pulse
  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulseScale;

  // ===== Simple contact book (name → phone) =====
  final Map<String, String> _contacts = {
    'manya': '9890737718',
    'manyamit': '9890737718',
    'manya mit': '9890737718',
    'alok': '9876543210',
    'mom': '9998887777',
    'dad': '8887776666',
  };

  @override
  void initState() {
    super.initState();
    _initSpeech(); // async; we gate mic button if unavailable
    _startHintCycle();

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      lowerBound: 0.94,
      upperBound: 1.06,
    )..addStatusListener((s) {
        if (s == AnimationStatus.completed) _pulseCtrl.reverse();
        if (s == AnimationStatus.dismissed) _pulseCtrl.forward();
      });
    _pulseScale = CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut);

    _addMsg(Sender.ai,
        'Hi! Try:\n• **call manya**\n• **whatsapp alok hi**\n• **remind me in 2 minutes**\nOr ask me anything.');
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _listenTimeout?.cancel();
    _pulseCtrl.dispose();
    _textController.dispose();
    _scroll.dispose();
    _speech.cancel();
    super.dispose();
  }

  void _startHintCycle() {
    _hintTimer?.cancel();
    _hintTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted) return;
      setState(() => _hintIndex = (_hintIndex + 1) % _hints.length);
    });
  }

  // ================== Speech ==================
  Future<void> _initSpeech() async {
    try {
      final micOk = await _ensureMicPermission();
      if (!micOk) {
        setState(() {
          _speechAvailable = false;
          _status = 'Mic permission denied';
        });
        return;
      }

      // Ensure any previous session is stopped before init
      if (_speech.isListening) {
        await _speech.stop();
      }

      final ok = await _speech.initialize(
        onStatus: (s) => debugPrint('STT status: $s'),
        onError: (e) => debugPrint('STT error: $e'),
      );

      setState(() {
        _speechAvailable = ok;
        _status = ok ? 'Ready' : 'Speech not available';
      });
    } catch (e) {
      setState(() {
        _speechAvailable = false;
        _status = 'Speech init failed';
      });
      debugPrint('Speech init failed: $e');
    }
  }

  Future<bool> _ensureMicPermission() async {
    var st = await Permission.microphone.status;
    if (st.isGranted) return true;
    st = await Permission.microphone.request();
    return st.isGranted;
  }

  Future<void> _startListening() async {
    final ok = await _ensureMicPermission();
    if (!ok) {
      _snack('Microphone permission is required.');
      return;
    }

    if (!_speechAvailable) {
      await _initSpeech();
      if (!_speechAvailable) {
        _snack('Speech not available on this device.');
        return;
      }
    }

    // Cancel any stale session
    _listenTimeout?.cancel();
    if (_speech.isListening) {
      await _speech.stop();
      await Future.delayed(const Duration(milliseconds: 120));
    }

    setState(() {
      _status = 'Listening…';
      _heard = '—';
      _listening = true;
    });
    _pulseCtrl
      ..reset()
      ..forward();

    // Safety timeout
    _listenTimeout = Timer(const Duration(seconds: 12), () async {
      if (!mounted) return;
      if (_speech.isListening) {
        await _speech.stop();
      }
      setState(() {
        _listening = false;
        _status = 'Timed out';
      });
      _pulseCtrl.stop();
      _snack('Listening timed out. Try again.');
    });

    try {
      await _speech.listen(
        onResult: (res) => _onSpeechResult(res), // <— lambda avoids type issues
        listenOptions: stt.SpeechListenOptions(
          listenMode: stt.ListenMode.dictation,
          partialResults: false,
          cancelOnError: true,
        ),
      );
    } catch (e) {
      _listenTimeout?.cancel();
      setState(() {
        _status = 'Speech error';
        _listening = false;
      });
      _pulseCtrl.stop();
      _snack('Could not start speech: $e');
    }
  }

  // NOTE: dynamic type keeps compatibility across plugin API versions.
  void _onSpeechResult(dynamic res) {
    if (!mounted) return;
    try {
      final bool finalResult = (res.finalResult == true);
      final String words = (res.recognizedWords ?? '').toString().trim();

      if (finalResult) {
        _listenTimeout?.cancel();
        setState(() {
          _status = 'Result';
          _heard = words.isEmpty ? '—' : words;
          _listening = false;
        });
        _pulseCtrl.stop();
        if (words.isNotEmpty) {
          _addMsg(Sender.me, words);
          _handle(words);
        } else {
          _snack('I didn’t catch that. Try again.');
        }
      }
    } catch (e) {
      // If the structure differs, just stop listening gracefully.
      _listenTimeout?.cancel();
      setState(() {
        _status = 'Result';
        _listening = false;
      });
      _pulseCtrl.stop();
      _snack('Speech result error: $e');
    }
  }

  Future<void> _stopListening() async {
    _listenTimeout?.cancel();
    try {
      await _speech.stop();
    } finally {
      if (mounted) {
        setState(() {
          _listening = false;
          _status = 'Ready';
        });
        _pulseCtrl.stop();
      }
    }
  }

  // ================== LLM ==================
  Future<String> _askGemini(String prompt) async {
    final key = GEMINI_API_KEY.trim();
    if (key.isEmpty) throw Exception('GEMINI_KEY_MISSING');

    final combos = <Map<String, String>>[
      {'ver': 'v1', 'model': GEMINI_MODEL},
      {'ver': 'v1', 'model': 'gemini-2.0-flash'},
      {'ver': 'v1', 'model': 'gemini-1.5-pro-latest'},
      {'ver': 'v1beta', 'model': GEMINI_MODEL},
      {'ver': 'v1beta', 'model': 'gemini-1.5-flash'},
    ];

    Exception? lastErr;
    for (final c in combos) {
      final ver = c['ver']!, model = c['model']!;
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/$ver/models/$model:generateContent?key=$key',
      );
      final body = {
        'contents': [
          {'parts': [{'text': prompt}]}
        ]
      };

      try {
        final resp = await http
            .post(uri, headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode == 200) {
          final data = jsonDecode(resp.body) as Map<String, dynamic>;
          final cand = (data['candidates'] as List?)?.cast<Map<String, dynamic>>();
          final text = cand != null &&
                  cand.isNotEmpty &&
                  (cand.first['content']?['parts'] as List?) != null &&
                  (cand.first['content']['parts'] as List).isNotEmpty
              ? ((cand.first['content']['parts'] as List).first['text']?.toString() ?? '')
              : '';
          return text.isNotEmpty ? text.trim() : 'Okay.';
        }
        if (resp.statusCode != 404) throw Exception('Gemini HTTP ${resp.statusCode}: ${resp.body}');
      } catch (e) {
        lastErr = Exception('Gemini ($ver/$model) error: $e');
      }
    }
    throw lastErr ?? Exception('Gemini: no working model/endpoint found');
  }

  Future<String> _askOpenAI(String prompt) async {
    final key = OPENAI_API_KEY.trim();
    if (key.isEmpty) throw Exception('OPENAI_KEY_MISSING');

    final uri = Uri.parse('https://api.openai.com/v1/responses');
    final body = {
      'model': OPENAI_MODEL,
      'input': prompt,
      'max_output_tokens': 300,
      'temperature': 0.2,
    };

    final resp = await http
        .post(uri, headers: {'Authorization': 'Bearer $key', 'Content-Type': 'application/json'},
            body: jsonEncode(body))
        .timeout(const Duration(seconds: 20));

    if (resp.statusCode == 200) {
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final text = (data['output_text'] ?? '').toString().trim();
      if (text.isNotEmpty) return text;
      try {
        final output = data['output'] as List?;
        final first = (output != null && output.isNotEmpty) ? output.first as Map<String, dynamic> : null;
        final content = first?['content'] as List?;
        final t = content != null && content.isNotEmpty ? content.first['text']?.toString() : null;
        return (t ?? 'Okay.').trim();
      } catch (_) {
        return 'Okay.';
      }
    } else {
      throw Exception('LLM HTTP ${resp.statusCode}: ${resp.body}');
    }
  }

  Future<String> _askHybrid(String userText) async {
    if (GEMINI_API_KEY.trim().isNotEmpty) {
      try {
        return await _askGemini(userText);
      } catch (e) {
        if (OPENAI_API_KEY.trim().isNotEmpty) {
          try {
            return await _askOpenAI(userText);
          } catch (_) {}
        }
        return 'Gemini error: $e';
      }
    }
    if (OPENAI_API_KEY.trim().isNotEmpty) {
      try {
        return await _askOpenAI(userText);
      } catch (e) {
        return 'OpenAI error: $e';
      }
    }
    return 'LLM offline — local mode. You said: “$userText”. Try: call manya · whatsapp alok hi · remind me in 2 minutes.';
  }

  // ================== Parser / Actions ==================
  void _addMsg(Sender who, String text) {
    setState(() {
      _messages.add(ChatMessage(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        sender: who,
        text: text,
      ));
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent + 160,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  String _onlyDigits(String s) => s.replaceAll(RegExp(r'[^0-9]'), '');

  String _normalizeForWhatsApp(String digits) {
    if (digits.startsWith('91')) return digits; // India default
    return digits.length == 10 ? '91$digits' : digits;
  }

  Future<void> _openDialer(String digits) async {
    final uri = Uri(scheme: 'tel', path: digits);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _snack('Could not open dialer.');
    }
  }

  Future<void> _openSms(String digits, String msg) async {
    final uri = Uri(scheme: 'sms', path: digits, queryParameters: {'body': msg});
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _snack('Could not open SMS.');
    }
  }

  Future<void> _openWhatsApp(String digits, String msg) async {
    final waUri = Uri.parse('whatsapp://send?phone=$digits&text=${Uri.encodeComponent(msg)}');
    if (await canLaunchUrl(waUri)) {
      await launchUrl(waUri, mode: LaunchMode.externalApplication);
      return;
    }
    final web = Uri.parse('https://wa.me/$digits?text=${Uri.encodeComponent(msg)}');
    if (!await launchUrl(web, mode: LaunchMode.externalApplication)) {
      _snack('WhatsApp not installed — and web fallback failed.');
    }
  }

  String _normalizeName(String s) => s.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ').trim();

  String? _lookupContactDigits(String raw) {
    final norm = _normalizeName(raw).replaceAll(' ', '');
    if (_contacts.containsKey(norm)) return _contacts[norm];
    for (final e in _contacts.entries) {
      if (norm.contains(e.key)) return e.value;
    }
    return null;
  }

  String _wordsToDigits(String input) {
    final map = <String, String>{
      'zero': '0', 'oh': '0',
      'one': '1', 'won': '1',
      'two': '2', 'to': '2', 'too': '2',
      'three': '3', 'tree': '3',
      'four': '4', 'for': '4',
      'five': '5', 'six': '6',
      'seven': '7', 'eight': '8', 'ate': '8',
      'nine': '9',
    };
    var s = input.toLowerCase();
    s = s.replaceAll(RegExp(r'[-,]+'), ' ');
    if (RegExp(r'\d').hasMatch(s)) return s;
    final parts = s.split(RegExp(r'\s+'));
    final out = StringBuffer();
    for (final w in parts) {
      if (map.containsKey(w)) {
        out.write(map[w]);
      } else {
        out.write('$w ');
      }
    }
    return out.toString();
  }

  Future<void> _handle(String rawInput) async {
    // normalize numeric pronunciations and collapse spaces in numbers
    String normalizedNumbers = _wordsToDigits(rawInput);
    final text =
        normalizedNumbers.toLowerCase().replaceAll(RegExp(r'(\d)[\s-]+(\d)'), r'$1$2').trim();

    // ==== CALL ====
    final mCall = RegExp(r'^(call|dial)\s+(?:to\s+)?(.+)$').firstMatch(text);
    if (mCall != null) {
      final who = mCall.group(2)!.trim();
      String? digits = _lookupContactDigits(who) ??
          (RegExp(r'^[+0-9\s-]{5,}$').hasMatch(who) ? _onlyDigits(who) : null);
      if (digits != null && digits.length >= 5) {
        await _openDialer(digits);
        _addMsg(Sender.system, '📞 Opening dialer: $digits');
      } else {
        _addMsg(Sender.system, '❓ I couldn’t find that contact or number.');
      }
      return;
    }

    // ==== WHATSAPP ====
    final mWa =
        RegExp(r'^(?:whatsapp|wa)\s+(?:to\s+)?(.+?)(?:\s+(.*))?$').firstMatch(text);
    if (mWa != null) {
      final who = (mWa.group(1) ?? '').trim();
      final msg = (mWa.group(2) ?? '').trim();
      String? digits = _lookupContactDigits(who) ??
          (RegExp(r'^[+0-9\s-]{5,}$').hasMatch(who) ? _onlyDigits(who) : null);

      if (digits != null && digits.length >= 5) {
        final wa = _normalizeForWhatsApp(digits);
        await _openWhatsApp(wa, msg.isEmpty ? 'Hi' : msg);
        _addMsg(Sender.system, '🟢 Opening WhatsApp: $wa');
      } else {
        _addMsg(Sender.system, '❓ Say a contact or phone digits for WhatsApp.');
      }
      return;
    }

    // ==== SMS/TEXT ====
    final mSms = RegExp(
            r'^(?:text|sms|message|send(?:\s+message)?)\s+(?:to\s+)?(.+?)(?:\s+(.*))?$')
        .firstMatch(text);
    if (mSms != null) {
      final who = (mSms.group(1) ?? '').trim();
      final msg = (mSms.group(2) ?? '').trim();
      String? digits = _lookupContactDigits(who) ??
          (RegExp(r'^[+0-9\s-]{5,}$').hasMatch(who) ? _onlyDigits(who) : null);

      if (digits != null && digits.length >= 5) {
        await _openSms(digits, msg.isEmpty ? 'Hi' : msg);
        _addMsg(Sender.system, '✉️ Opening SMS: $digits');
      } else {
        _addMsg(Sender.system, '❓ Say a contact or phone digits for SMS.');
      }
      return;
    }

    // ==== Reminder (demo) ====
    final mRIn =
        RegExp(r'^remind me (?:to\s+)?(.+?) in (\d+)\s+minutes?$').firstMatch(text);
    if (mRIn != null) {
      final msg = mRIn.group(1)!.trim();
      final minutes = int.parse(mRIn.group(2)!);
      _addMsg(Sender.system, '⏰ (Demo) Would remind "$msg" in $minutes minutes.');
      return;
    }

    // Otherwise, LLM
    setState(() {
      _status = 'Thinking…';
      _isSending = true;
    });
    final answer = await _askHybrid(rawInput);
    if (!mounted) return;
    setState(() {
      _status = 'Ready';
      _isSending = false;
    });
    _addMsg(Sender.ai, answer);
  }

  // ================== UI ==================
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final purple = cs.primary;

    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        appBar: AppBar(
          title: const Text('Voice Native'),
          backgroundColor: purple.withOpacity(0.08),
          foregroundColor: purple,
          elevation: 0,
          actions: [
            IconButton(
              tooltip: 'Test AI',
              onPressed: _isSending
                  ? null
                  : () async {
                      setState(() {
                        _status = 'Thinking…';
                        _isSending = true;
                      });
                      final ans = await _askHybrid('Say "pong" once.');
                      if (!mounted) return;
                      setState(() {
                        _status = 'Ready';
                        _isSending = false;
                      });
                      _addMsg(Sender.ai, ans);
                    },
              icon: const Icon(Icons.bolt),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              // Status row – Wrap avoids overflow
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _Chip(label: 'Status', value: _status, color: purple),
                    _Chip(label: 'Heard', value: _heard),
                  ],
                ),
              ),

              // Chat
              Expanded(
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  physics: const BouncingScrollPhysics(),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: _messages.length,
                  itemBuilder: (context, i) {
                    final m = _messages[i];
                    final me = m.sender == Sender.me;
                    final isAi = m.sender == Sender.ai;
                    final long = m.text.length > 220;
                    final expanded = _expanded.contains(m.id);

                    final bubble = _Bubble(
                      id: m.id,
                      text: m.text,
                      isMe: me,
                      isAi: isAi,
                      long: long,
                      expanded: expanded,
                      onToggle: () {
                        setState(() {
                          if (expanded) {
                            _expanded.remove(m.id);
                          } else {
                            _expanded.add(m.id);
                          }
                        });
                      },
                      color: me ? const Color(0xFFEDE9FE) : Colors.white,
                    );
                    final time = TimeOfDay.fromDateTime(m.time).format(context);
                    final avatar = CircleAvatar(
                      radius: 14,
                      backgroundColor:
                          isAi ? purple : (me ? Colors.grey.shade500 : Colors.blueGrey),
                      child: Icon(isAi ? Icons.smart_toy : (me ? Icons.person : Icons.info),
                          size: 16, color: Colors.white),
                    );

                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisAlignment:
                            me ? MainAxisAlignment.end : MainAxisAlignment.start,
                        children: [
                          if (!me) avatar,
                          if (!me) const SizedBox(width: 8),
                          Flexible(
                            child: Column(
                              crossAxisAlignment:
                                  me ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                              children: [
                                bubble,
                                const SizedBox(height: 4),
                                Text(time,
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.black.withOpacity(0.45))),
                              ],
                            ),
                          ),
                          if (me) const SizedBox(width: 8),
                          if (me) avatar,
                        ],
                      ),
                    );
                  },
                ),
              ),

              // Composer + Send + Mic (stacked; no clashes)
              Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  bottom: 16 + MediaQuery.of(context).padding.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            child: TextField(
                              key: ValueKey(_hintIndex),
                              controller: _textController,
                              textInputAction: TextInputAction.send,
                              decoration: InputDecoration(
                                hintText: _hints[_hintIndex],
                              ),
                              maxLines: 3,
                              minLines: 1,
                              onSubmitted: (v) {
                                final t = v.trim();
                                if (t.isEmpty) return;
                                _addMsg(Sender.me, t);
                                _handle(t);
                                _textController.clear();
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 48,
                          height: 48,
                          child: IconButton.filled(
                            onPressed: _isSending
                                ? null
                                : () {
                                    final v = _textController.text.trim();
                                    if (v.isEmpty) return;
                                    _addMsg(Sender.me, v);
                                    _handle(v);
                                    _textController.clear();
                                  },
                            icon: _isSending
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.send),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        ScaleTransition(
                          scale: _listening ? _pulseScale : const AlwaysStoppedAnimation(1.0),
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: IconButton.filledTonal(
                              onPressed: _listening ? _stopListening : _startListening,
                              icon: Icon(_listening ? Icons.mic_off : Icons.mic),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ===== Pretty UI bits =====
class _Chip extends StatelessWidget {
  final String label, value;
  final Color? color;
  const _Chip({required this.label, required this.value, this.color});
  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.secondary;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.withOpacity(0.18)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          )
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label: ', style: TextStyle(fontWeight: FontWeight.w600, color: c)),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final String id;
  final String text;
  final bool isMe;
  final bool isAi;
  final bool long;
  final bool expanded;
  final VoidCallback onToggle;
  final Color color;
  const _Bubble({
    super.key,
    required this.id,
    required this.text,
    required this.isMe,
    required this.isAi,
    required this.long,
    required this.expanded,
    required this.onToggle,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(18),
      topRight: const Radius.circular(18),
      bottomLeft: Radius.circular(isMe ? 18 : 4),
      bottomRight: Radius.circular(isMe ? 4 : 18),
    );

    final content = GestureDetector(
      onTap: long ? onToggle : null,
      child: SelectableText(
        text,
        maxLines: expanded ? null : (long ? 8 : null),
      ),
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color,
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          )
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          content,
          if (long)
            TextButton.icon(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: onToggle,
              icon: Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 18),
              label: Text(expanded ? 'Show less' : 'Show more'),
            ),
        ],
      ),
    );
  }
}
