package org.forescoop.ventus.pirateweather

import android.content.Context
import android.content.SharedPreferences
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

class PirateWeatherMonthlyLimitException : PirateWeatherException(null, "Pirate Weather monthly call budget reached")

interface PirateWeatherUsageStore {
    fun getString(key: String): String?
    fun getInt(key: String): Int?
    fun putString(key: String, value: String)
    fun putInt(key: String, value: Int)
}

class InMemoryPirateWeatherUsageStore : PirateWeatherUsageStore {
    private val values = ConcurrentHashMap<String, Any>()

    override fun getString(key: String): String? = values[key] as? String
    override fun getInt(key: String): Int? = values[key] as? Int
    override fun putString(key: String, value: String) {
        values[key] = value
    }
    override fun putInt(key: String, value: Int) {
        values[key] = value
    }

    fun entries(): Map<String, Any> = values.toMap()
}

class SharedPreferencesPirateWeatherUsageStore(private val preferences: SharedPreferences) : PirateWeatherUsageStore {
    override fun getString(key: String): String? = preferences.getString(key, null)
    override fun getInt(key: String): Int? = if (preferences.contains(key)) preferences.getInt(key, 0) else null
    override fun putString(key: String, value: String) {
        preferences.edit().putString(key, value).apply()
    }
    override fun putInt(key: String, value: Int) {
        preferences.edit().putInt(key, value).apply()
    }

    companion object {
        const val PREFERENCES_NAME = "pirateweather"

        fun from(context: Context): SharedPreferencesPirateWeatherUsageStore =
            SharedPreferencesPirateWeatherUsageStore(context.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE))
    }
}

class PirateWeatherUsage(
    private val store: PirateWeatherUsageStore = InMemoryPirateWeatherUsageStore(),
    val monthlyLimit: Int = DEFAULT_MONTHLY_LIMIT,
    private val clock: () -> Long = System::currentTimeMillis
) {
    val callsThisMonth: Int
        @Synchronized get() = if (store.getString(MONTH_KEY) == month(clock())) store.getInt(CALLS_KEY) ?: 0 else 0

    val remainingFromServer: Int?
        @Synchronized get() = store.getInt(REMAINING_KEY)

    @Synchronized
    fun reserveCall(fingerprint: String) {
        val now = clock()
        val month = month(now)
        if (store.getString(MONTH_KEY) != month) {
            store.putString(MONTH_KEY, month)
            store.putInt(CALLS_KEY, 0)
        }
        val calls = store.getInt(CALLS_KEY) ?: 0
        if (calls >= monthlyLimit) throw PirateWeatherMonthlyLimitException()
        val remaining = store.getInt(REMAINING_KEY)
        if (remaining != null && remaining <= 0 &&
            store.getString(REMAINING_FINGERPRINT_KEY) == fingerprint &&
            store.getString(REMAINING_DAY_KEY) == day(now)
        ) throw PirateWeatherMonthlyLimitException()
        store.putInt(CALLS_KEY, calls + 1)
    }

    @Synchronized
    fun recordRemaining(remaining: Int, fingerprint: String) {
        store.putInt(REMAINING_KEY, remaining)
        store.putString(REMAINING_FINGERPRINT_KEY, fingerprint)
        store.putString(REMAINING_DAY_KEY, day(clock()))
    }

    companion object {
        const val DEFAULT_MONTHLY_LIMIT = 9_000
        const val MONTH_KEY = "pirateweather.usage.month"
        const val CALLS_KEY = "pirateweather.usage.calls"
        const val REMAINING_KEY = "pirateweather.usage.remaining"
        const val REMAINING_FINGERPRINT_KEY = "pirateweather.usage.remaining.key"
        const val REMAINING_DAY_KEY = "pirateweather.usage.remaining.day"

        fun fingerprint(apiKey: String): String =
            MessageDigest.getInstance("SHA-256").digest(apiKey.toByteArray()).take(8).joinToString("") { String.format(Locale.US, "%02x", it) }

        fun month(millis: Long): String {
            val date = Instant.ofEpochMilli(millis).atOffset(ZoneOffset.UTC)
            return String.format(Locale.US, "%04d-%02d", date.year, date.monthValue)
        }

        fun day(millis: Long): String {
            val date = Instant.ofEpochMilli(millis).atOffset(ZoneOffset.UTC)
            return String.format(Locale.US, "%04d-%02d-%02d", date.year, date.monthValue, date.dayOfMonth)
        }
    }
}
