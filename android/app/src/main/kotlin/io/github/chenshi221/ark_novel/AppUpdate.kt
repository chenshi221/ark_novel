package io.github.chenshi221.ark_novel

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File

class UpdateFileProvider : FileProvider()

internal object AppUpdate {
    private val versionPattern = Regex("""[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}""")

    // 只接受版本号。文件必须位于应用自己的更新缓存目录中。
    fun install(activity: Activity, version: String?, result: MethodChannel.Result) {
        if (version == null || !versionPattern.matches(version)) {
            result.error("invalid_apk", null, null)
            return
        }
        val apk = File(activity.cacheDir, "ark_updates/ArkNovel-$version-android-arm64.apk")
        Thread {
            val error = try {
                verify(activity, apk, version)
            } catch (_: Exception) {
                readError(apk)
            }
            activity.runOnUiThread {
                when {
                    error != null -> result.error(error, null, null)
                    activity.isFinishing || activity.isDestroyed -> result.error("unavailable", null, null)
                    else -> openInstaller(activity, apk, result)
                }
            }
        }.start()
    }

    private fun readError(apk: File) = if (apk.exists()) "read_failed" else "missing_apk"

    @Suppress("DEPRECATION")
    private fun verify(activity: Activity, apk: File, version: String): String? {
        if (!apk.isFile || !apk.canRead()) return readError(apk)
        if (apk.canonicalFile != File(activity.cacheDir.canonicalFile, "ark_updates/${apk.name}")) return "invalid_apk"
        val pm = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val candidate = pm.getPackageArchiveInfo(apk.path, flags) ?: return readError(apk)
        if (candidate.packageName != activity.packageName) return "wrong_package"
        if (candidate.versionName != version) return "invalid_apk"
        val installed = pm.getPackageInfo(activity.packageName, flags)

        // 必须是相同且非空的当前签名集合，不接受仅在签名轮换历史里出现过的证书。
        fun PackageInfo.signers() = (if (Build.VERSION.SDK_INT >= 28) signingInfo?.apkContentsSigners else signatures)?.toSet().orEmpty()
        val signers = installed.signers()
        if (signers.isEmpty() || signers != candidate.signers()) return "wrong_signature"
        fun PackageInfo.code() = if (Build.VERSION.SDK_INT >= 28) longVersionCode else versionCode.toLong()
        if (candidate.code() <= installed.code()) return "old_apk"
        return null
    }

    private fun openInstaller(activity: Activity, apk: File, result: MethodChannel.Result) {
        try {
            if (!apk.isFile || !apk.canRead()) {
                result.error(readError(apk), null, null)
                return
            }
            if (Build.VERSION.SDK_INT >= 26 && !activity.packageManager.canRequestPackageInstalls()) {
                // 用户返回后主动点「继续安装」，重新验证安装包和权限。
                val uri = Uri.fromParts("package", activity.packageName, null)
                val pages = listOf(
                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, uri),
                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES),
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, uri),
                    Intent(Settings.ACTION_SETTINGS),
                )
                for (page in pages) {
                    try {
                        activity.startActivity(page)
                    } catch (_: ActivityNotFoundException) {
                        continue
                    } catch (_: SecurityException) {
                        continue
                    }
                    result.success(false)
                    return
                }
                result.error("permission_unavailable", null, null)
                return
            }
            val content = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
            activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(content, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            })
            result.success(true)
        } catch (_: Exception) {
            result.error("unavailable", null, null)
        }
    }
}
