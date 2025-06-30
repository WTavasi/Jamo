//
//  AddGoalViewController.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 25/06/2025.
//

import UIKit
//This protocol notifies the GoalsViewController when a new goal has been added by the user
protocol AddGoalViewControllerDelegate: AnyObject {
    func didAddGoal()
}
//This viewcontroller pecifically allows a user to input a new goal, then saves it
class AddGoalViewController: UIViewController {

    @IBOutlet weak var goalTextField: UITextField!
    //Delegate sends updates back to the GoalsViewController
    weak var delegate: AddGoalViewControllerDelegate?

    override func viewDidLoad() {
        super.viewDidLoad()
        
    }

    //Action that runs when save button is clicked
    @IBAction func saveGoalTapped(_ sender: UIButton) {
        //Makes sure that the goal field is not empty
        guard let goalText = goalTextField.text, !goalText.isEmpty else {
            showAlert(message: "Please enter a goal.")
            return
        }

        //If successful, a new goal object is created and added to the GoalDataManager
        let newGoal = Goal(title: goalText)
        GoalDataManager.shared.addGoal(newGoal)
        
        //Delegate receives notification to refresh goals list, then navigates back to GoalsViewController
        delegate?.didAddGoal()
        navigationController?.popViewController(animated: true)
    }

    //Shows alert only when input is invalid
    private func showAlert(message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
