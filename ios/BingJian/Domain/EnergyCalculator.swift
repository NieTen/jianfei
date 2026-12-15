import Foundation

struct DailySummary: Sendable {
    var day: String
    var intake: Double?
    var expenditure: Double?
    var forecast: Double?
    var deficit: Double?
    var resting: Double?
    var active: Double?
    var weight: Double?
    var steps: Double?
    /// 当天运动记录：次数、时长与已知能量，用于首页展示，并在缺少健康活动能量时参与估算。
    var workoutCount = 0
    var workoutMinutes: Double?
    var workoutKcal: Double?
    var method = "数据不足"
    var complete = false
    var completenessScore = 0
    var missingMeals: [String] = []
    var missingNutrients: [String] = []
    var protein: Double?
    var carbs: Double?
    var fat: Double?
    var isFinished = false
}

struct TrendPoint: Identifiable, Sendable {
    var id: String { day }
    var day: String
    var date: Date
    var value: Double
}

enum EnergyCalculator {
    static func latestProfile(_ records: [AppRecord], day: String) -> BodyProfile {
        records.filter { $0.kind == "profile" && $0.deletedAt == nil && $0.businessDate <= day }
            .sorted { ($0.businessDate, $0.updatedAt) > ($1.businessDate, $1.updatedAt) }
            .first?.decode(BodyProfile.self) ?? BodyProfile()
    }

    static func weight(_ records: [AppRecord], day: String, exactDay: Bool = false) -> Double? {
        let candidates = records.filter {
            $0.kind == "weight" && $0.deletedAt == nil && (exactDay ? $0.businessDate == day : $0.businessDate <= day)
        }.compactMap { record -> (String, String, WeightEntry)? in
            guard let weight = record.decode(WeightEntry.self), !weight.hidden, !weight.sourceDeleted else { return nil }
            return (record.businessDate, record.id, weight)
        }
        guard let newestDay = candidates.map(\.0).max() else { return nil }
        let value = candidates.filter { $0.0 == newestDay }.sorted {
            let lhs = $0.2
            let rhs = $1.2
            // 兼容旧记录中的代表标记，但始终以当天最后一次测量为准。
            let leftDate = TimeFormat.parse(lhs.measuredAt) ?? .distantPast
            let rightDate = TimeFormat.parse(rhs.measuredAt) ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            if lhs.source != rhs.source { return lhs.source == "manual" }
            return $0.1 < $1.1
        }.first?.2
        return value?.correctedWeightKg ?? value?.weightKg
    }

    static func bmr(profile: BodyProfile, weight: Double?, day: String) -> Double? {
        guard !profile.recordingOnly, let weight, let height = profile.heightCm else { return nil }
        var age = profile.age
        if let birthday = profile.birthDate,
           let birth = TimeFormat.window(birthday, timezone: profile.timezone)?.start,
           let today = TimeFormat.window(day, timezone: profile.timezone)?.start {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: profile.timezone) ?? .current
            age = calendar.dateComponents([.year], from: birth, to: today).year
        }
        guard let age, age >= 18, ["male", "female"].contains(profile.sexForFormula) else { return nil }
        return 10 * weight + 6.25 * height - 5 * Double(age) + (profile.sexForFormula == "male" ? 5 : -161)
    }

    /// 步行、跑步、徒步的消耗已体现在步数里，与步数估算取较大值，避免重复叠加。
    static let stepBasedWorkouts: Set<String> = ["步行", "跑步", "徒步"]

    /// 未填写步长时按身高的 0.414 倍估算。
    static func strideLength(profile: BodyProfile) -> Double? {
        profile.stepLengthM ?? profile.heightCm.map { $0 * 0.414 / 100 }
    }

    static func summary(records: [AppRecord], day: String, now: Date = Date()) -> DailySummary {
        let profile = latestProfile(records, day: day)
        let valid = records.filter { $0.deletedAt == nil && $0.businessDate == day }
        let weight = weight(records, day: day)
        let health = valid.filter { $0.kind == "health_day" }.sorted { $0.updatedAt > $1.updatedAt }.first?.decode(HealthDay.self)
        let status = valid.filter { $0.kind == "daily_status" }.sorted { $0.updatedAt > $1.updatedAt }.first?.decode(DailyStatus.self)
        let workouts = valid.filter { $0.kind == "workout" }.compactMap { $0.decode(WorkoutEntry.self) }.filter { !$0.sourceDeleted }
        var result = DailySummary(day: day)
        result.weight = weight
        result.steps = health?.steps
        result.workoutCount = workouts.count
        result.workoutMinutes = workouts.isEmpty ? health?.workoutMinutes : workouts.reduce(0) { $0 + $1.durationMinutes }
        let knownWorkoutEnergy = workouts.compactMap(\.energyKcal)
        result.workoutKcal = knownWorkoutEnergy.isEmpty ? nil : knownWorkoutEnergy.reduce(0, +)
        guard let window = TimeFormat.window(day, timezone: profile.timezone, startMinutes: profile.dayStartMinutes) else { return result }
        let elapsed = max(0, min(now, window.end).timeIntervalSince(window.start))
        let basal = bmr(profile: profile, weight: weight, day: day)
        result.isFinished = now >= window.end
        var restingSource: String?
        if let resting = health?.restingKcal, let coverage = health?.restingCoverage, coverage >= 0.95 {
            result.resting = resting
            restingSource = "健康静息能量"
        } else if let basal {
            result.resting = basal * elapsed / 86400
            restingSource = "基础代谢估算"
        }
        // 活动消耗优先用健康活动能量；它通常已包含运动，只在运动记录更大时取运动记录，不相加。
        var activeSource: String?
        if let active = health?.activeKcal {
            result.active = max(active, result.workoutKcal ?? 0)
            activeSource = "健康活动能量"
        } else {
            var stepEstimate: Double?
            if let steps = health?.steps, let weight, let stride = strideLength(profile: profile) {
                stepEstimate = 0.5 * weight * steps * stride / 1000
            }
            let stepWorkoutEnergy = workouts.filter { stepBasedWorkouts.contains($0.activityType) }.compactMap(\.energyKcal)
            let otherWorkoutEnergy = workouts.filter { !stepBasedWorkouts.contains($0.activityType) }.compactMap(\.energyKcal)
            if stepEstimate != nil || !stepWorkoutEnergy.isEmpty || !otherWorkoutEnergy.isEmpty {
                result.active = max(stepEstimate ?? 0, stepWorkoutEnergy.reduce(0, +)) + otherWorkoutEnergy.reduce(0, +)
                activeSource = stepEstimate == nil ? "运动记录" : workouts.isEmpty ? "步数估算" : "步数与运动估算"
            }
        }
        if let resting = result.resting, let active = result.active, let restingSource, let activeSource {
            result.expenditure = resting + active
            result.method = "\(restingSource) + \(activeSource)"
        } else if let basal {
            result.expenditure = basal * elapsed / 86400 * profile.activityFactor
            result.method = "按身体参数和活动水平估算"
        }
        // 全天预测：有实测活动时以“已消耗 + 剩余时段按活动水平估算”滚动更新，运动多的日子不会被低估。
        if let basal {
            let fullDay = basal * window.duration / 86400 * profile.activityFactor
            if result.active != nil, let expenditure = result.expenditure {
                let remaining = max(0, window.end.timeIntervalSince(max(now, window.start)))
                result.forecast = expenditure + basal * min(remaining, window.duration) / 86400 * profile.activityFactor
            } else {
                result.forecast = fullDay
            }
        }
        let meals = valid.filter { $0.kind == "meal" }.compactMap { $0.decode(MealEntry.self) }
        var confirmed = Set<String>()
        var pending = false
        var knownEnergy = false
        var proteinTotal = 0.0
        var carbsTotal = 0.0
        var fatTotal = 0.0
        var missing = Set<String>()
        var intake: Decimal = 0
        for meal in meals {
            if meal.status == "draft" || (TimeFormat.parse(meal.eatenAt) ?? now) > now {
                pending = true
                continue
            }
            confirmed.insert(meal.mealType)
            knownEnergy = knownEnergy || meal.status == "skipped"
            for food in meal.items {
                if let value = food.kcal { intake += Decimal(value); knownEnergy = true } else { missing.insert("热量") }
                if let value = food.protein { proteinTotal += value } else { missing.insert("蛋白质") }
                if let value = food.carbs { carbsTotal += value } else { missing.insert("碳水") }
                if let value = food.fat { fatTotal += value } else { missing.insert("脂肪") }
            }
        }
        let routine = status?.routineMeals ?? profile.routineMeals
        result.missingMeals = routine.filter { !confirmed.contains($0) }
        result.missingNutrients = missing.sorted()
        // 未记录时显示已记录摄入为零；已确认但热量未知的食物仍保留未知状态。
        result.intake = knownEnergy || !missing.contains("热量") ? NSDecimalNumber(decimal: intake).doubleValue : nil
        result.protein = confirmed.isEmpty || missing.contains("蛋白质") ? nil : proteinTotal
        result.carbs = confirmed.isEmpty || missing.contains("碳水") ? nil : carbsTotal
        result.fat = confirmed.isEmpty || missing.contains("脂肪") ? nil : fatTotal
        result.complete = status?.intakeComplete == true && result.missingMeals.isEmpty && !pending && !missing.contains("热量")
        result.completenessScore = Int((Double(Set(routine).intersection(confirmed).count) / Double(max(1, routine.count)) * 100).rounded())
        if let expenditure = result.expenditure, let intake = result.intake, !missing.contains("热量") {
            result.deficit = expenditure - intake
        }
        return result
    }

    static func weightTrend(_ records: [AppRecord], days: Int, movingAverage: Bool = false) -> [TrendPoint] {
        let today = Date()
        let profile = latestProfile(records, day: TimeFormat.day())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: profile.timezone) ?? .current
        return (0..<days).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let day = TimeFormat.day(date, timezone: profile.timezone, startMinutes: profile.dayStartMinutes)
            if !movingAverage {
                guard let value = weight(records, day: day, exactDay: true) else { return nil }
                return TrendPoint(day: day, date: date, value: value)
            }
            let values = (0..<7).compactMap { prior -> Double? in
                guard let previous = calendar.date(byAdding: .day, value: -prior, to: date) else { return nil }
                return weight(records, day: TimeFormat.day(previous, timezone: profile.timezone, startMinutes: profile.dayStartMinutes), exactDay: true)
            }
            guard values.count >= 3 else { return nil }
            return TrendPoint(day: day, date: date, value: values.reduce(0, +) / Double(values.count))
        }
    }
}
