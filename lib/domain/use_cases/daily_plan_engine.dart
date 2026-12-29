import 'dart:convert';
import 'dart:math' as math;

import '../models/quran_models.dart';

/// How many calm daily reminders Mathani schedules automatically.
enum ReminderIntensity {
  /// 2/day: Morning Wird (07:15) + Evening Review (19:30).
  calm('هادئ', 2),

  /// 3/day (default): Morning (07:15) + Afternoon Old Hifz (16:00) + Evening (20:00).
  balanced('متوازن', 3),

  /// 4/day: Dawn/Morning (06:30) + Midday (12:30) + Asr Old Hifz (16:30) + Night (21:00).
  intensive('مكثّف', 4);

  const ReminderIntensity(this.labelAr, this.dailyCount);
  final String labelAr;
  final int dailyCount;
}

/// Simple HH:MM time value for a reminder slot (pure Dart, easy to persist).
class ReminderTimeSlot {
  const ReminderTimeSlot(this.hour, this.minute);

  final int hour;
  final int minute;

  String toCompactString() =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  static ReminderTimeSlot? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return null;
    return ReminderTimeSlot(h, m);
  }
}

/// User's daily Quran reading/Hifz plan & reminder cadence.
class DailyPlanConfig {
  const DailyPlanConfig({
    this.dailyAyahGoal = 10,
    this.intensity = ReminderIntensity.balanced,
    this.morningTime = const ReminderTimeSlot(7, 15),
    this.middayTime = const ReminderTimeSlot(12, 30),
    this.afternoonTime = const ReminderTimeSlot(16, 0),
    this.eveningTime = const ReminderTimeSlot(20, 0),
  });

  final int dailyAyahGoal;
  final ReminderIntensity intensity;
  final ReminderTimeSlot morningTime;
  final ReminderTimeSlot middayTime;
  final ReminderTimeSlot afternoonTime;
  final ReminderTimeSlot eveningTime;

  static const List<int> goalPresets = [5, 10, 15, 20];

  DailyPlanConfig copyWith({
    int? dailyAyahGoal,
    ReminderIntensity? intensity,
    ReminderTimeSlot? morningTime,
    ReminderTimeSlot? middayTime,
    ReminderTimeSlot? afternoonTime,
    ReminderTimeSlot? eveningTime,
  }) {
    return DailyPlanConfig(
      dailyAyahGoal: dailyAyahGoal ?? this.dailyAyahGoal,
      intensity: intensity ?? this.intensity,
      morningTime: morningTime ?? this.morningTime,
      middayTime: middayTime ?? this.middayTime,
      afternoonTime: afternoonTime ?? this.afternoonTime,
      eveningTime: eveningTime ?? this.eveningTime,
    );
  }

  /// Active daily reminder slots for the selected [intensity].
  List<({String id, String labelAr, ReminderTimeSlot time})> get activeSlots =>
      switch (intensity) {
        ReminderIntensity.calm => [
            (id: 'morning', labelAr: 'الصباح (الورد والقراءة)', time: morningTime),
            (id: 'evening', labelAr: 'المساء (مراجعة الحفظ)', time: eveningTime),
          ],
        ReminderIntensity.balanced => [
            (id: 'morning', labelAr: 'الصباح (الورد والقراءة)', time: morningTime),
            (id: 'afternoon', labelAr: 'العصر (الحفظ القديم)', time: afternoonTime),
            (id: 'evening', labelAr: 'المساء (مراجعة اليوم)', time: eveningTime),
          ],
        ReminderIntensity.intensive => [
            (id: 'morning', labelAr: 'الفجر/الصباح (الورد)', time: morningTime),
            (id: 'midday', labelAr: 'الظهر (قراءة سريعة)', time: middayTime),
            (id: 'afternoon', labelAr: 'العصر (الحفظ القديم)', time: afternoonTime),
            (id: 'evening', labelAr: 'المساء (تثبيت اليوم)', time: eveningTime),
          ],
      };

  String toJson() => jsonEncode({
        'dailyAyahGoal': dailyAyahGoal,
        'intensity': intensity.name,
        'morning': morningTime.toCompactString(),
        'midday': middayTime.toCompactString(),
        'afternoon': afternoonTime.toCompactString(),
        'evening': eveningTime.toCompactString(),
      });

  static DailyPlanConfig fromJson(String? raw) {
    if (raw == null || raw.isEmpty) return const DailyPlanConfig();
    try {
      final m = (jsonDecode(raw) as Map).cast<String, Object?>();
      final intensityName = m['intensity'] as String?;
      final intensity = ReminderIntensity.values.firstWhere(
        (x) => x.name == intensityName,
        orElse: () => ReminderIntensity.balanced,
      );
      return DailyPlanConfig(
        dailyAyahGoal: ((m['dailyAyahGoal'] as num?)?.toInt() ?? 10).clamp(1, 200),
        intensity: intensity,
        morningTime: ReminderTimeSlot.tryParse(m['morning'] as String?) ?? const ReminderTimeSlot(7, 15),
        middayTime: ReminderTimeSlot.tryParse(m['midday'] as String?) ?? const ReminderTimeSlot(12, 30),
        afternoonTime: ReminderTimeSlot.tryParse(m['afternoon'] as String?) ?? const ReminderTimeSlot(16, 0),
        eveningTime: ReminderTimeSlot.tryParse(m['evening'] as String?) ?? const ReminderTimeSlot(20, 0),
      );
    } catch (_) {
      return const DailyPlanConfig();
    }
  }
}

/// Persisted daily reading/reciting/review activity & gentle streak tracker.
class DailyActivityLog {
  const DailyActivityLog({
    this.lastActiveDateKey = '',
    this.todayAyahs = 0,
    this.todaySessions = 0,
    this.currentStreak = 0,
    this.bestStreak = 0,
  });

  final String lastActiveDateKey;
  final int todayAyahs;
  final int todaySessions;
  final int currentStreak;
  final int bestStreak;

  static String dateKey(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  static DateTime? _parseKey(String key) {
    final parts = key.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  /// Effective today count (returns 0 if last activity was before today).
  int effectiveTodayAyahs(DateTime now) =>
      lastActiveDateKey == dateKey(now) ? todayAyahs : 0;

  /// Effective streak with 1-day gentle grace (still alive if active yesterday).
  int effectiveStreak(DateTime now) {
    if (lastActiveDateKey.isEmpty || currentStreak <= 0) return 0;
    final last = _parseKey(lastActiveDateKey);
    if (last == null) return 0;
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(last).inDays;
    if (diff <= 1) return currentStreak;
    return 0;
  }

  /// Records reading/reciting/reviewing [ayahs] right now and updates streak.
  DailyActivityLog record({
    required DateTime now,
    required int ayahs,
    int sessions = 1,
  }) {
    final safeAyahs = math.max(1, ayahs);
    final todayKey = dateKey(now);
    final today = DateTime(now.year, now.month, now.day);

    if (lastActiveDateKey == todayKey) {
      final nextStreak = math.max(1, currentStreak);
      return DailyActivityLog(
        lastActiveDateKey: todayKey,
        todayAyahs: todayAyahs + safeAyahs,
        todaySessions: todaySessions + sessions,
        currentStreak: nextStreak,
        bestStreak: math.max(bestStreak, nextStreak),
      );
    }

    final last = _parseKey(lastActiveDateKey);
    final diff = last == null ? 999 : today.difference(last).inDays;
    // Allow 1-day rest grace (diff == 1 or 2 keeps streak alive gently).
    final nextStreak = (diff >= 1 && diff <= 2 && currentStreak > 0) ? currentStreak + 1 : 1;
    return DailyActivityLog(
      lastActiveDateKey: todayKey,
      todayAyahs: safeAyahs,
      todaySessions: sessions,
      currentStreak: nextStreak,
      bestStreak: math.max(bestStreak, nextStreak),
    );
  }

  String toJson() => jsonEncode({
        'lastActiveDateKey': lastActiveDateKey,
        'todayAyahs': todayAyahs,
        'todaySessions': todaySessions,
        'currentStreak': currentStreak,
        'bestStreak': bestStreak,
      });

  static DailyActivityLog fromJson(String? raw) {
    if (raw == null || raw.isEmpty) return const DailyActivityLog();
    try {
      final m = (jsonDecode(raw) as Map).cast<String, Object?>();
      return DailyActivityLog(
        lastActiveDateKey: m['lastActiveDateKey'] as String? ?? '',
        todayAyahs: (m['todayAyahs'] as num?)?.toInt() ?? 0,
        todaySessions: (m['todaySessions'] as num?)?.toInt() ?? 0,
        currentStreak: (m['currentStreak'] as num?)?.toInt() ?? 0,
        bestStreak: (m['bestStreak'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return const DailyActivityLog();
    }
  }
}

/// Classic 3-tier Huffaz review classification powered by real FSRS card state.
class HifzReviewQueues {
  const HifzReviewQueues({
    required this.oldHifz,
    required this.recentReview,
    required this.newHifz,
  });

  /// Memorized/older branches needing priority reinforcement (`reps >= 4`,
  /// `>= 10 days` since last review, or overdue by `>= 2 days`).
  final List<FsrsCardState> oldHifz;

  /// Recently learned due branches (`reps 1..3`, not yet old Hifz).
  final List<FsrsCardState> recentReview;

  /// Unstarted/new branches ready for fresh Hifz (`reps == 0`).
  final List<FsrsCardState> newHifz;

  static double estimatedRetrievability(FsrsCardState card, DateTime now) {
    if (card.lastReviewAt == null || card.stability <= 0) return 0.0;
    final elapsedDays = math.max(0.0, now.difference(card.lastReviewAt!).inMinutes / 1440.0);
    return math.pow(1.0 + elapsedDays / (9.0 * card.stability), -1.0).toDouble();
  }

  static int daysSinceLastReview(FsrsCardState card, DateTime now) {
    if (card.lastReviewAt == null) return 0;
    return math.max(0, now.difference(card.lastReviewAt!).inDays);
  }

  static bool isOldHifz(FsrsCardState card, DateTime now) {
    if (card.reps == 0) return false;
    final overdueDays = now.difference(card.dueAt).inDays;
    final sinceLast = daysSinceLastReview(card, now);
    return card.reps >= 4 || sinceLast >= 10 || overdueDays >= 2;
  }

  static HifzReviewQueues partition(List<FsrsCardState> dueCards, DateTime now) {
    final oldList = <FsrsCardState>[];
    final recentList = <FsrsCardState>[];
    final newList = <FsrsCardState>[];

    for (final c in dueCards) {
      if (c.reps == 0) {
        newList.add(c);
      } else if (isOldHifz(c, now)) {
        oldList.add(c);
      } else {
        recentList.add(c);
      }
    }

    // Prioritize old Hifz by lowest retrievability (most faded first!).
    oldList.sort((a, b) =>
        estimatedRetrievability(a, now).compareTo(estimatedRetrievability(b, now)));
    recentList.sort((a, b) => a.dueAt.compareTo(b.dueAt));
    return HifzReviewQueues(
      oldHifz: oldList,
      recentReview: recentList,
      newHifz: newList,
    );
  }
}
