import ParallaxFeatures
import Testing

/// What About's credits read, and which of them open a license.
@Suite("About")
struct AboutScenarios {
    @Test("a credit reads its license and its address, and opens its license's full text, named on the page with what the component does")
    func aCreditWithItsLicense() throws {
        let nuke = try #require(Acknowledgement.all.first { $0.name == "Nuke" })

        #expect(nuke.rowSubtitle == "MIT · github.com/kean/Nuke")
        #expect(nuke.opensLicense)
        #expect(nuke.license == .mitNuke)
        #expect(Acknowledgement.opensLicenseHint == "Shows the full license text")
        #expect(nuke.licenseHeading == "Nuke · Image loading & caching")
        #expect(nuke.licenseSource == "github.com/kean/Nuke · MIT License")
    }

    @Test("a credit with no license upstream says so, and opens nothing")
    func aCreditWithoutALicense() throws {
        let sdk = try #require(Acknowledgement.all.first { $0.name == "jellyfin-sdk-swift" })

        #expect(sdk.rowSubtitle == "No license declared upstream · github.com/jellyfin/jellyfin-sdk-swift")
        #expect(!sdk.opensLicense)
        #expect(sdk.license == nil)
    }

    @Test("About's License row opens the GPL under Parallax's own heading")
    func parallaxsOwnLicense() {
        #expect(Acknowledgement.parallax.license == .gpl3)
        #expect(Acknowledgement.parallax.licenseHeading == "Parallax · This app")
        #expect(Acknowledgement.parallax.licenseSource == "github.com/eutialia/Parallax · GNU General Public License v3")
    }
}
