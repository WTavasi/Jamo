//
//  SignUpViewController.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 12/06/2025.
//

import UIKit

class SignUpViewController: UIViewController {
    @IBOutlet weak var nameTextField: UITextField!
    @IBOutlet weak var emailTextField: UITextField!
    @IBOutlet weak var passwordTextField: UITextField!
    @IBOutlet weak var confirmPasswordTextField: UITextField!
    @IBOutlet weak var idNumberTextField: UITextField!
    @IBOutlet weak var birthdayPicker: UIDatePicker!
    
    
    override func viewDidLoad() {
        super.viewDidLoad()
        //This prevents future dates from being available for selection
        birthdayPicker.maximumDate = Date()
    }
    
    @IBAction func signUpTapped(_ sender: UIButton) {
        let name = nameTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let email = emailTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = passwordTextField.text ?? ""
        let confirmPassword = confirmPasswordTextField.text ?? ""
        let idNumber = idNumberTextField.text ?? ""
        let birthday = birthdayPicker.date
        
        if name.isEmpty || email.isEmpty || password.isEmpty || confirmPassword.isEmpty || idNumber.isEmpty {
            showAlert("All fields are necessary for sign up. Please try again.")
            return
        }
        if !isValidEmail(email) {
            showAlert("Please enter a valid email.")
            return
        }
        //This sections lets the user confirm that the password entered is correct
        if password != confirmPassword {
            showAlert("Passwords do not match.")
            return
        }
        //This is based on the maximum number of allowed Kenyan ID Digits, which is 9
        if idNumber.count != 9 || !CharacterSet.decimalDigits.isSuperset(of: CharacterSet(charactersIn: idNumber)) {
            showAlert("ID number must be exactly 9 digits.")
            return
        }
        
        //  All validations passed
        print(" Sign-up successful!")
        print("Name: \(name), Email: \(email), Birthday: \(birthday), ID: \(idNumber)")
        
        //This section works similarly to what is in the "loginViewController" file where it routes the user to the login page and sets it as the root
        if let loginVC = storyboard?.instantiateViewController(withIdentifier: "LoginViewController"),
           let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let sceneDelegate = windowScene.delegate as? SceneDelegate {
                    
        let navVC = UINavigationController(rootViewController: loginVC)
            sceneDelegate.window?.rootViewController = navVC
            sceneDelegate.window?.makeKeyAndVisible()
        }
        
    }
    
    //This is the same function as the one in the log in page
    private func showAlert(_ message: String){
        let alert = UIAlertController(title: "Signup error detected.", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    //This function verifies that the email follows basic naming conventions. It rejects emails that don't follow the format
    private func isValidEmail(_ email: String) -> Bool {
        let validEmailAddress = ".+@.+\\..+"
        return NSPredicate(format: "SELF MATCHES %@", validEmailAddress).evaluate(with: email)
    }
}
