package com.margelo.nitro.espprovtoolkit

import android.content.Context
import android.content.pm.PackageManager
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.facebook.react.bridge.ReactApplicationContext
import com.margelo.nitro.core.Promise
import android.os.Handler
import android.os.Looper
import com.facebook.react.modules.core.PermissionAwareActivity

typealias LocationStatusCallback = (level: PTLocationAccess) -> Promise<Boolean>

class LocationPermissionHelper(val context: ReactApplicationContext) {

    private var cbCount: Int = 0
    private val callbacks: MutableMap<Int, LocationStatusCallback> = mutableMapOf()
    private val mainHandler = Handler(Looper.getMainLooper())

    // Remembers that this library has shown the system prompt once. Android itself cannot
    // tell "never asked" from "denied for good": in both cases the permission is not granted
    // and shouldShowRequestPermissionRationale() is false.
    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    // A request whose answer hasn't come yet; "asked" is saved with the answer, not before:
    // if the system shows no dialog, the user was not asked.
    @Volatile private var requestInFlight = false
    // A user who picked "approximate" is asked for precise at most once per app run.
    @Volatile private var askedForPreciseThisRun = false

    private val lcObserver = object : DefaultLifecycleObserver {
        override fun onResume(owner: LifecycleOwner) {
            handleOnResume()
        }
    }

    init {
        // Register lifecycle observer on main thread
        // Activity reference is not stored — only used transiently here
        mainHandler.post {
            (context.currentActivity as? AppCompatActivity)
                ?.lifecycle
                ?.addObserver(lcObserver)
        }
    }

    private fun getActivity(): AppCompatActivity {
        return context.currentActivity as? AppCompatActivity
            ?: throw IllegalStateException(
                "Current activity is not an AppCompatActivity. Found: ${context.currentActivity?.javaClass?.name}"
            )
    }

    fun registerCallback(callback: LocationStatusCallback): Int {
        val curId = cbCount
        cbCount += 1
        callbacks[curId] = callback
        return curId
    }

    fun removeCallback(id: Int): Boolean {
        if (callbacks.containsKey(id)) {
            callbacks.remove(id)
            return true
        }
        return false
    }

    private fun isGranted(permission: String): Boolean =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    fun getCurrentPermission(): PTLocationAccess {
        // Reading the Wi-Fi name needs precise location; approximate alone is not enough.
        if (isGranted(android.Manifest.permission.ACCESS_FINE_LOCATION)) {
            return PTLocationAccess.GRANTED
        }
        // Same contract as iOS: NOT_DETERMINED until the user has been asked once, DENIED
        // after that. Before, a fresh install reported DENIED straight away, so callers
        // that only ask on NOT_DETERMINED never showed the system prompt.
        if (!prefs.getBoolean(KEY_LOCATION_REQUESTED, false)) {
            return PTLocationAccess.NOT_DETERMINED
        }
        return PTLocationAccess.DENIED
    }

    fun requestPermission() {
        val access = getCurrentPermission()
        if (access == PTLocationAccess.GRANTED || requestInFlight) {
            return
        }
        // Ask once, like iOS: after the first answer a request does nothing. Callers tend to
        // request again while the prompt is still up or right after it closes (the app goes
        // to the background and back), which showed the prompt a second time.
        // The exception: a user who picked "approximate" can be asked once more for precise,
        // which Android shows as its own upgrade dialog.
        val approximateOnly = isGranted(android.Manifest.permission.ACCESS_COARSE_LOCATION)
        val mayAskForPrecise = approximateOnly && !askedForPreciseThisRun
        if (access != PTLocationAccess.NOT_DETERMINED && !mayAskForPrecise) {
            return
        }
        if (approximateOnly) askedForPreciseThisRun = true
        val activity = getActivity()
        // Android 12+ ignores a request for precise location alone: ask for both, and the user
        // picks precise or approximate.
        val permissions = arrayOf(
            android.Manifest.permission.ACCESS_FINE_LOCATION,
            android.Manifest.permission.ACCESS_COARSE_LOCATION
        )
        requestInFlight = true
        if (activity is PermissionAwareActivity) {
            activity.requestPermissions(permissions, Constants.LOCATION_REQUEST_CODE) { requestCode, _, _ ->
                if (requestCode != Constants.LOCATION_REQUEST_CODE) {
                    false
                } else {
                    answered()
                    true
                }
            }
        } else {
            // No answer callback: the answer is in when the app is back in front (handleOnResume).
            activity.requestPermissions(permissions, Constants.LOCATION_REQUEST_CODE)
        }
    }

    private fun answered() {
        if (!requestInFlight) return
        requestInFlight = false
        prefs.edit().putBoolean(KEY_LOCATION_REQUESTED, true).apply()
    }

    private fun handleOnResume() {
        answered()
        val curState = getCurrentPermission()
        for (cb in callbacks.values) {
            cb(curState)
        }
    }

    private companion object {
        const val PREFS_NAME = "esp_prov_toolkit"
        const val KEY_LOCATION_REQUESTED = "location_permission_requested"
    }
}