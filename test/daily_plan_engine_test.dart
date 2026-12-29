import 'package:ayah_atlas/domain/models/quran_models.dart';
import 'package:ayah_atlas/domain/use_cases/daily_plan_engine.dart';
import 'package:flutter_test/flutter_test.dart';

FsrsCardState _card({
  required String id,
  required int reps,
  required double stability,
  required DateTime dueAt,
  DateTime? lastReviewAt,
}) {
  return FsrsCardState(
    targetId: id,
    surahNumber: 2,
    branchId: id,
    titleAr: 'سورة البقرة • $id',
    stability: stability,
    difficulty: 5.0,
    reps: reps,
    lapses: 0,
    state: reps == 0 ? 'new' : 'review',
    dueAt: dueAt,
    lastReviewAt: lastReviewAt,
  );
}

void main() {
  group('DailyPlanConfig', () {
    test('JSON round-trip preserves goal, intensity, and slot times', () {
      const config = DailyPlanConfig(
        dailyAyahGoal: 15,
        intensity: ReminderIntensity.intensive,
        morningTime: ReminderTimeSlot(6, 30),
        middayTime: ReminderTimeSlot(12, 45),
        afternoonTime: ReminderTimeSlot(16, 15),
        eveningTime: ReminderTimeSlot(21, 0),
      );

      final decoded = DailyPlanConfig.fromJson(config.toJson());
      expect(decoded.dailyAyahGoal, 15);
      expect(decoded.intensity, ReminderIntensity.intensive);
      expect(decoded.morningTime.toCompactString(), '06:30');
      expect(decoded.middayTime.toCompactString(), '12:45');
      expect(decoded.afternoonTime.toCompactString(), '16:15');
      expect(decoded.eveningTime.toCompactString(), '21:00');
    });

    test('activeSlots counts match calm (2), balanced (3), intensive (4)', () {
      expect(
        const DailyPlanConfig(intensity: ReminderIntensity.calm).activeSlots.length,
        2,
      );
      expect(
        const DailyPlanConfig(intensity: ReminderIntensity.balanced).activeSlots.length,
        3,
      );
      expect(
        const DailyPlanConfig(intensity: ReminderIntensity.intensive).activeSlots.length,
        4,
      );
    });
  });

  group('DailyActivityLog', () {
    test('records same day, next day, 1-day rest grace, and resets after >= 3 days', () {
      final day1 = DateTime(2026, 12, 1, 9, 0);
      var log = const DailyActivityLog().record(now: day1, ayahs: 4);
      expect(log.effectiveTodayAyahs(day1), 4);
      expect(log.effectiveStreak(day1), 1);

      // Same day accumulates ayahs & keeps streak at 1.
      log = log.record(now: DateTime(2026, 12, 1, 18, 0), ayahs: 6);
      expect(log.effectiveTodayAyahs(day1), 10);
      expect(log.todaySessions, 2);
      expect(log.effectiveStreak(day1), 1);

      // Next day increments streak.
      final day2 = DateTime(2026, 12, 2, 10, 0);
      expect(log.effectiveTodayAyahs(day2), 0);
      expect(log.effectiveStreak(day2), 1);
      log = log.record(now: day2, ayahs: 5);
      expect(log.effectiveStreak(day2), 2);

      // 1-day rest grace (skip day3, active on day4 -> diff == 2).
      final day4 = DateTime(2026, 12, 4, 8, 0);
      log = log.record(now: day4, ayahs: 8);
      expect(log.effectiveStreak(day4), 3);
      expect(log.bestStreak, 3);

      // Gap >= 3 days resets streak to 1 while preserving bestStreak.
      final day7 = DateTime(2026, 12, 7, 8, 0);
      expect(log.effectiveStreak(day7), 0);
      log = log.record(now: day7, ayahs: 3);
      expect(log.effectiveStreak(day7), 1);
      expect(log.bestStreak, 3);
    });
  });

  group('HifzReviewQueues', () {
    test('partitions oldHifz, recentReview, and newHifz and sorts oldHifz by lowest retrievability', () {
      final now = DateTime(2026, 12, 29, 10, 0);
      final newCard = _card(id: 'new_1', reps: 0, stability: 0, dueAt: now);
      final recentCard = _card(
        id: 'recent_1',
        reps: 2,
        stability: 3,
        dueAt: now.subtract(const Duration(hours: 4)),
        lastReviewAt: now.subtract(const Duration(days: 3)),
      );
      final oldStronger = _card(
        id: 'old_stronger',
        reps: 5,
        stability: 14,
        dueAt: now.subtract(const Duration(days: 3)),
        lastReviewAt: now.subtract(const Duration(days: 12)),
      );
      final oldFaded = _card(
        id: 'old_faded',
        reps: 4,
        stability: 2,
        dueAt: now.subtract(const Duration(days: 5)),
        lastReviewAt: now.subtract(const Duration(days: 20)),
      );

      final queues = HifzReviewQueues.partition(
        [newCard, recentCard, oldStronger, oldFaded],
        now,
      );

      expect(queues.newHifz.map((c) => c.targetId), ['new_1']);
      expect(queues.recentReview.map((c) => c.targetId), ['recent_1']);
      expect(queues.oldHifz.map((c) => c.targetId), ['old_faded', 'old_stronger']);
    });
  });
}
