import XCTest
@testable import BingJian

final class EnergyCalculatorTests: XCTestCase {
    func testMaleFormula() {
        var profile = BodyProfile()
        profile.heightCm = 175
        profile.age = 30
        profile.sexForFormula = "male"
        XCTAssertEqual(EnergyCalculator.bmr(profile: profile, weight: 70, day: "2026-11-03"), 1648.75)
    }

    func testFoodPortion() {
        let food = FoodItem(name: "测试食物", amount: 150, basisAmount: 100, basisKcal: 116, consumedFraction: 0.8)
        XCTAssertEqual(food.kcal ?? 0, 139.2, accuracy: 0.0001)
    }

    func testDaylightSavingWindow() {
        let value = TimeFormat.window("2026-03-08", timezone: "America/New_York")
        XCTAssertEqual(value?.duration, 23 * 3600)
    }

    func testMissingWeightDoesNotBecomeZero() {
        XCTAssertNil(EnergyCalculator.weight([], day: "2026-11-03"))
    }

    /// 与后台 test_domain 的运动用例使用相同参数：全天基础代谢 1600kcal，正午时已过半天。
    private func activityRecords(health: HealthDay?, workouts: [WorkoutEntry]) throws -> [AppRecord] {
        var profile = BodyProfile()
        profile.heightCm = 168
        profile.age = 31
        profile.sexForFormula = "male"
        profile.timezone = "UTC"
        var records = [try AppRecord(kind: "profile", day: "2026-11-01", value: profile),
                       try AppRecord(kind: "weight", day: "2026-11-03",
                                     value: WeightEntry(measuredAt: "2026-11-03T07:00:00Z", weightKg: 70))]
        if let health { records.append(try AppRecord(kind: "health_day", day: "2026-11-03", value: health)) }
        for (offset, workout) in workouts.enumerated() {
            records.append(try AppRecord(kind: "workout", day: "2026-11-03", value: workout, id: "workout-\(offset)"))
        }
        return records
    }

    private func workout(_ type: String, minutes: Double, kcal: Double) -> WorkoutEntry {
        WorkoutEntry(startAt: "2026-11-03T08:00:00Z", endAt: "2026-11-03T09:00:00Z", activityType: type,
                     durationMinutes: minutes, energyKcal: kcal, sourceId: UUID().uuidString)
    }

    func testWorkoutEnergyCountsWhenHealthActiveMissing() throws {
        let records = try activityRecords(health: nil, workouts: [workout("骑行", minutes: 40, kcal: 300)])
        let summary = EnergyCalculator.summary(records: records, day: "2026-11-03", now: TimeFormat.parse("2026-11-03T12:00:00Z")!)
        XCTAssertEqual(summary.active ?? 0, 300, accuracy: 0.001)
        XCTAssertEqual(summary.expenditure ?? 0, 1100, accuracy: 0.001)
        XCTAssertEqual(summary.forecast ?? 0, 2060, accuracy: 0.001)
        XCTAssertEqual(summary.workoutCount, 1)
        XCTAssertEqual(summary.workoutMinutes ?? 0, 40, accuracy: 0.001)
    }

    func testStepsAndWalkingWorkoutDoNotDoubleCount() throws {
        var health = HealthDay(timezone: "UTC", windowStart: "2026-11-03T00:00:00Z", windowEnd: "2026-11-03T12:00:00Z")
        health.steps = 10000
        let records = try activityRecords(health: health, workouts: [workout("步行", minutes: 30, kcal: 200),
                                                                    workout("骑行", minutes: 20, kcal: 100)])
        let summary = EnergyCalculator.summary(records: records, day: "2026-11-03", now: TimeFormat.parse("2026-11-03T12:00:00Z")!)
        XCTAssertEqual(summary.active ?? 0, 343.432, accuracy: 0.001)
        XCTAssertEqual(summary.expenditure ?? 0, 1143.432, accuracy: 0.001)
    }

    func testHealthActiveEnergyIsNotAddedToWorkouts() throws {
        var health = HealthDay(timezone: "UTC", windowStart: "2026-11-03T00:00:00Z", windowEnd: "2026-11-03T12:00:00Z")
        health.activeKcal = 150
        let records = try activityRecords(health: health, workouts: [workout("跑步", minutes: 35, kcal: 400)])
        let summary = EnergyCalculator.summary(records: records, day: "2026-11-03", now: TimeFormat.parse("2026-11-03T12:00:00Z")!)
        XCTAssertEqual(summary.active ?? 0, 400, accuracy: 0.001)
        XCTAssertEqual(summary.expenditure ?? 0, 1200, accuracy: 0.001)
    }

    func testUnknownNutritionRemainsMissing() throws {
        let meal = MealEntry(eatenAt: "2026-11-03T08:00:00Z", status: "confirmed", items: [FoodItem(name: "食物")])
        let record = try AppRecord(kind: "meal", day: "2026-11-03", value: meal)
        let summary = EnergyCalculator.summary(records: [record], day: "2026-11-03",
                                                now: TimeFormat.parse("2026-11-04T12:00:00Z")!)
        XCTAssertNil(summary.intake)
        XCTAssertNil(summary.protein)
        XCTAssertFalse(summary.complete)
    }
}
